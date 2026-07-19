#!/usr/bin/env python3

import argparse
import pathlib
import re
import subprocess
import sys
import tomllib


CREATE_FDW_RE = re.compile(
    r"CREATE\s+FOREIGN\s+DATA\s+WRAPPER\s+(?P<wrapper>[a-zA-Z0-9_]+)\s+"
    r"HANDLER\s+(?P<handler>[a-zA-Z0-9_]+)\s+VALIDATOR\s+(?P<validator>[a-zA-Z0-9_]+)",
    re.IGNORECASE | re.DOTALL,
)
PACKAGE_NAME_RE = re.compile(r"fdw_package_name\s+'([^']+)'", re.IGNORECASE)
VERSION_ROW_RE = re.compile(
    r"^\|\s*([^|]+?)\s*\|\s*`([^`]+)`\s*\|\s*`([^`]+)`\s*\|\s*([^|]+?)\s*\|$",
    re.MULTILINE,
)


def load_toml(path: pathlib.Path) -> dict:
    with path.open("rb") as fh:
        return tomllib.load(fh)


def find_native_fdws(cargo_toml: dict) -> list[str]:
    return list(cargo_toml["features"]["native_fdws"])


def parse_wasm_catalog_entry(path: pathlib.Path) -> dict | None:
    if path.name == "index.md":
        return None
    text = path.read_text()
    if "fdw_package_url" not in text or "fdw_package_name" not in text:
        return None

    package_name_match = PACKAGE_NAME_RE.search(text)
    version_match = VERSION_ROW_RE.search(text)
    if not package_name_match or not version_match:
        return None

    stem = path.stem
    return {
        "fdw_name": f"{stem}_fdw",
        "package_name": package_name_match.group(1),
        "package_version": version_match.group(1).strip(),
        "package_url": version_match.group(2).strip(),
        "package_checksum": version_match.group(3).strip(),
        "required_wrappers_version": version_match.group(4).strip(),
    }


def find_wasm_catalog_entries(wrappers_root: pathlib.Path) -> list[dict]:
    catalog_dir = wrappers_root / "docs" / "catalog"
    entries = []
    for path in sorted(catalog_dir.glob("*.md")):
        entry = parse_wasm_catalog_entry(path)
        if entry is not None:
            entries.append(entry)
    return entries


def find_registration(feature: str, wrappers_root: pathlib.Path) -> tuple[str, str, str]:
    candidates = [
        wrappers_root / "wrappers" / "src" / "fdw" / feature / "tests.rs",
        wrappers_root / "wrappers" / "src" / "fdw" / feature / "README.md",
    ]
    for path in candidates:
        if not path.exists():
            continue
        text = path.read_text()
        match = CREATE_FDW_RE.search(text)
        if match:
            return match.group("wrapper"), match.group("handler"), match.group("validator")
    searched = ", ".join(str(path) for path in candidates)
    raise RuntimeError(f"could not extract CREATE FOREIGN DATA WRAPPER metadata for {feature}; checked {searched}")


def render_shell_array(name: str, values: list[str]) -> str:
    lines = [f"{name}=("]
    for value in values:
        lines.append(f'    "{value}"')
    lines.append(")")
    return "\n".join(lines)


def find_wrappers_version(cargo_toml: dict) -> str:
    return cargo_toml["package"]["version"]


def find_pgrx_version(cargo_toml: dict) -> str:
    dependency = cargo_toml["dependencies"]["pgrx"]
    version = dependency["version"] if isinstance(dependency, dict) else dependency
    return version.lstrip("=")


def find_rust_version(workspace_toml: dict) -> str:
    return workspace_toml["workspace"]["package"]["rust-version"]


def find_git_head(wrappers_root: pathlib.Path) -> str:
    try:
        return subprocess.check_output(
            ["git", "-C", str(wrappers_root), "rev-parse", "HEAD"],
            text=True,
        ).strip()
    except Exception:
        return "unknown"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--wrappers-root", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()

    wrappers_root = pathlib.Path(args.wrappers_root).resolve()
    output = pathlib.Path(args.output).resolve()
    cargo_path = wrappers_root / "wrappers" / "Cargo.toml"

    cargo_toml = load_toml(cargo_path)
    workspace_toml = load_toml(wrappers_root / "Cargo.toml")
    wrappers_version = find_wrappers_version(cargo_toml)
    pgrx_version = find_pgrx_version(cargo_toml)
    rust_version = find_rust_version(workspace_toml)
    wrappers_git_head = find_git_head(wrappers_root)
    native_fdws = find_native_fdws(cargo_toml)
    wasm_entries = find_wasm_catalog_entries(wrappers_root)
    wasm_fdws = [entry["fdw_name"] for entry in wasm_entries]

    registrations = []
    for feature in native_fdws:
        wrapper, handler, validator = find_registration(feature, wrappers_root)
        registrations.append(f"{feature}|{wrapper}|{handler}|{validator}")

    wasm_package_metadata = []
    for entry in wasm_entries:
        wasm_package_metadata.append(
            "|".join(
                [
                    entry["fdw_name"],
                    entry["package_name"],
                    entry["package_version"],
                    entry["package_url"],
                    entry["package_checksum"],
                    entry["required_wrappers_version"],
                ]
            )
        )

    content = "\n".join(
        [
            "#!/bin/bash",
            "# Generated by generate_wrappers_metadata.py from a local supabase/wrappers checkout.",
            "",
            f'WRAPPERS_VERSION="{wrappers_version}"',
            f'WRAPPERS_GIT_HEAD="{wrappers_git_head}"',
            f'UPSTREAM_PGRX_VERSION="{pgrx_version}"',
            f'WRAPPERS_RUST_VERSION="{rust_version}"',
            "",
            render_shell_array("NATIVE_FDWS", native_fdws),
            "",
            render_shell_array("WASM_FDWS", wasm_fdws),
            "",
            render_shell_array("FDW_REGISTRATIONS", registrations),
            "",
            render_shell_array("WASM_PACKAGE_METADATA", wasm_package_metadata),
            "",
        ]
    )
    output.write_text(content)
    return 0


if __name__ == "__main__":
    sys.exit(main())
