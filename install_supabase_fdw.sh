#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PG_USER="${PG_USER:-postgres}"
PG_PASSWORD="${PG_PASSWORD:-postgres}"
PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_DATABASE="${PG_DATABASE:-postgres}"

WRAPPERS_REPO="${WRAPPERS_REPO:-https://github.com/supabase/wrappers.git}"
INSTALL_DIR="${INSTALL_DIR:-${HOME}/supabase-wrappers}"
PG_VERSION="${PG_VERSION:-18}"
PGRX_VERSION_OVERRIDE="${PGRX_VERSION:-}"
LIBCLANG_PATH="${LIBCLANG_PATH:-}"
SKIP_SYSTEM_DEPS="${SKIP_SYSTEM_DEPS:-false}"
SKIP_PGRX_INIT="${SKIP_PGRX_INIT:-false}"
REFRESH_METADATA="${REFRESH_METADATA:-false}"
METADATA_FILE="${METADATA_FILE:-${SCRIPT_DIR}/wrappers_metadata.sh}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

if [ ! -f "$METADATA_FILE" ]; then
    echo "Missing metadata file: $METADATA_FILE" >&2
    exit 1
fi

# shellcheck source=/dev/null
source "$METADATA_FILE"

PGRX_VERSION="${PGRX_VERSION_OVERRIDE:-${UPSTREAM_PGRX_VERSION:-0.16.1}}"

SELECTED_FDW=""
BUILD_ONLY=false
INSTALL_ONLY=false
PRINT_WASM_PACKAGE=false
REPORT_WRAPPERS=()
REPORT_STATUSES=()

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

usage() {
    local exit_code="${1:-0}"
    cat <<EOF
Usage: $0 [OPTIONS]

Options:
  --build-only              Only build, do not register in PostgreSQL
  --install-only            Only register in PostgreSQL; assume binaries are already installed
  --fdw <name>              Scope the run to a specific FDW
  --pg-version <version>    PostgreSQL major version
  --pg-user <user>          PostgreSQL user
  --pg-password <password>  PostgreSQL password
  --pg-host <host>          PostgreSQL host
  --pg-port <port>          PostgreSQL port
  --pg-database <db>        PostgreSQL database
  --install-dir <dir>       Local checkout path for supabase/wrappers
  --repo <url>              Wrappers git repository URL
  --skip-system-deps        Skip system package installation
  --skip-pgrx-init          Skip cargo-pgrx install/init
  --refresh-metadata        Regenerate local metadata from the upstream checkout
  --print-wasm-package      Print latest Wasm package metadata for --fdw <name>
  --list                    List supported FDWs
  --help                    Show this help message

Environment variables:
  PG_USER, PG_PASSWORD, PG_HOST, PG_PORT, PG_DATABASE
  PG_VERSION, INSTALL_DIR, WRAPPERS_REPO, PGRX_VERSION, LIBCLANG_PATH
  SKIP_SYSTEM_DEPS=true, SKIP_PGRX_INIT=true, REFRESH_METADATA=true
EOF
    echo ""
    echo "Available Native FDWs:"
    printf '  - %s\n' "${NATIVE_FDWS[@]}"
    echo ""
    echo "Available WASM FDWs:"
    printf '  - %s\n' "${WASM_FDWS[@]}"
    exit "$exit_code"
}

array_contains() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        if [ "$item" = "$needle" ]; then
            return 0
        fi
    done
    return 1
}

require_command() {
    local cmd="$1"
    local message="$2"
    if ! command -v "$cmd" >/dev/null 2>&1; then
        log_error "$message"
        exit 1
    fi
}

version_lt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]
}

psql_cmd() {
    PGPASSWORD="$PG_PASSWORD" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" "$@"
}

sql_quote() {
    printf "%s" "$1" | sed "s/'/''/g"
}

fdw_to_catalog_name() {
    printf '%s' "${1%_fdw}"
}

is_native_fdw() {
    array_contains "$1" "${NATIVE_FDWS[@]}"
}

is_wasm_fdw() {
    array_contains "$1" "${WASM_FDWS[@]}"
}

validate_selected_fdw() {
    if [ -z "$SELECTED_FDW" ]; then
        return 0
    fi
    if is_native_fdw "$SELECTED_FDW" || is_wasm_fdw "$SELECTED_FDW"; then
        return 0
    fi
    log_error "Unknown FDW: $SELECTED_FDW"
    echo ""
    usage 1
}

validate_modes() {
    if [ "$BUILD_ONLY" = true ] && [ "$INSTALL_ONLY" = true ]; then
        log_error "--build-only and --install-only cannot be used together."
        exit 1
    fi
    if [ "$PRINT_WASM_PACKAGE" = true ] && [ -z "$SELECTED_FDW" ]; then
        log_error "--print-wasm-package requires --fdw <name>."
        exit 1
    fi
}

pg_bindir() {
    pg_config --bindir
}

pg_libdir() {
    pg_config --pkglibdir
}

pg_sharedir() {
    pg_config --sharedir
}

check_dependencies() {
    log_info "Checking dependencies..."
    require_command rustc "Rust is not installed. Please install Rust first."
    require_command cargo "Cargo is not installed. Please install Rust/Cargo first."
    require_command pg_config "pg_config not found. Please install PostgreSQL development packages."
    require_command git "Git is not installed. Please install git first."
    if [ "$BUILD_ONLY" = false ] || [ "$INSTALL_ONLY" = true ]; then
        require_command psql "psql not found. PostgreSQL client tools are required for registration."
    fi
    local version_output
    version_output="$(pg_config --version)"
    if [[ ! "$version_output" =~ "PostgreSQL ${PG_VERSION}" ]]; then
        log_warn "pg_config reports: $version_output"
        log_warn "Expected PostgreSQL ${PG_VERSION}. Proceeding anyway."
    fi
    local rust_version
    rust_version="$(rustc --version | awk '{print $2}')"
    if [ -n "${WRAPPERS_RUST_VERSION:-}" ] && version_lt "$rust_version" "$WRAPPERS_RUST_VERSION"; then
        log_error "Rust ${rust_version} is too old; upstream wrappers requires Rust ${WRAPPERS_RUST_VERSION} or newer."
        exit 1
    fi
    log_info "All dependencies satisfied."
}

install_system_dependencies() {
    log_info "Installing system dependencies..."
    if command -v apt-get >/dev/null 2>&1; then
        sudo apt-get update
        sudo apt-get install -y \
            build-essential \
            libssl-dev \
            pkg-config \
            libclang-dev \
            clang \
            cmake \
            libreadline-dev \
            zlib1g-dev \
            flex \
            bison
    elif command -v dnf >/dev/null 2>&1; then
        sudo dnf install -y \
            gcc \
            gcc-c++ \
            make \
            openssl-devel \
            pkgconfig \
            clang-devel \
            clang \
            cmake \
            readline-devel \
            zlib-devel \
            flex \
            bison
    elif command -v yum >/dev/null 2>&1; then
        sudo yum install -y \
            gcc \
            gcc-c++ \
            make \
            openssl-devel \
            pkgconfig \
            clang-devel \
            clang \
            cmake \
            readline-devel \
            zlib-devel \
            flex \
            bison
    else
        log_warn "Unknown package manager. Install build dependencies manually or use --skip-system-deps."
    fi
}

install_pgrx() {
    log_info "Installing/updating pgrx..."
    cargo install cargo-pgrx --version "=${PGRX_VERSION}" --locked
    log_info "Initializing pgrx for PostgreSQL ${PG_VERSION}..."
    cargo pgrx init --pg"${PG_VERSION}" "$(pg_bindir)/pg_config"
}

clone_repository() {
    log_info "Syncing Supabase Wrappers repository..."
    if [ -d "$INSTALL_DIR/.git" ]; then
        git -C "$INSTALL_DIR" pull --ff-only origin main
    elif [ -d "$INSTALL_DIR" ]; then
        log_error "Install directory exists but is not a git checkout: $INSTALL_DIR"
        exit 1
    else
        git clone "$WRAPPERS_REPO" "$INSTALL_DIR"
    fi
}

refresh_metadata() {
    log_info "Refreshing wrapper metadata from upstream checkout..."
    python3 "$SCRIPT_DIR/generate_wrappers_metadata.py" \
        --wrappers-root "$INSTALL_DIR" \
        --output "$METADATA_FILE"
    # shellcheck source=/dev/null
    source "$METADATA_FILE"
    PGRX_VERSION="${PGRX_VERSION_OVERRIDE:-${UPSTREAM_PGRX_VERSION:-0.16.1}}"
}

build_fdw() {
    local fdw_name="$1"
    local feature_name="$fdw_name"
    if is_wasm_fdw "$fdw_name"; then
        feature_name="wasm_fdw"
    fi
    log_info "Building ${fdw_name} for PostgreSQL ${PG_VERSION}..."
    cd "$INSTALL_DIR/wrappers" || exit 1
    sudo CARGO_HOME="$HOME/.cargo" RUSTUP_HOME="$HOME/.rustup" PGRX_HOME="$HOME/.pgrx" ${LIBCLANG_PATH:+LIBCLANG_PATH="$LIBCLANG_PATH"} \
        "$HOME/.cargo/bin/cargo" pgrx install \
        --pg-config "$(pg_bindir)/pg_config" \
        --features "pg${PG_VERSION},${feature_name}" \
        --release
    log_info "Successfully built and installed ${fdw_name}"
}

build_all_fdws() {
    log_info "Building all supported FDWs..."
    cd "$INSTALL_DIR/wrappers" || exit 1
    sudo CARGO_HOME="$HOME/.cargo" RUSTUP_HOME="$HOME/.rustup" PGRX_HOME="$HOME/.pgrx" ${LIBCLANG_PATH:+LIBCLANG_PATH="$LIBCLANG_PATH"} \
        "$HOME/.cargo/bin/cargo" pgrx install \
        --pg-config "$(pg_bindir)/pg_config" \
        --features "pg${PG_VERSION},all_fdws" \
        --release
    log_info "Successfully built and installed all supported FDWs"
}

verify_installation_artifacts() {
    log_info "Verifying installed extension artifacts..."
    if [ ! -f "$(pg_sharedir)/extension/wrappers.control" ]; then
        log_error "Missing $(pg_sharedir)/extension/wrappers.control"
        exit 1
    fi
    if ! compgen -G "$(pg_sharedir)/extension/wrappers--*.sql" >/dev/null; then
        log_error "No wrappers SQL files found under $(pg_sharedir)/extension"
        exit 1
    fi
    if ! compgen -G "$(pg_libdir)/wrappers*.so" >/dev/null; then
        log_error "No wrappers shared library found under $(pg_libdir)"
        exit 1
    fi

    if [ -n "${WRAPPERS_VERSION:-}" ]; then
        if [ ! -f "$(pg_sharedir)/extension/wrappers--${WRAPPERS_VERSION}.sql" ]; then
            log_error "Expected SQL file for metadata version ${WRAPPERS_VERSION}: $(pg_sharedir)/extension/wrappers--${WRAPPERS_VERSION}.sql"
            exit 1
        fi

        if ! compgen -G "$(pg_libdir)/wrappers-${WRAPPERS_VERSION}.so" >/dev/null; then
            log_error "Expected shared library for metadata version ${WRAPPERS_VERSION}: $(pg_libdir)/wrappers-${WRAPPERS_VERSION}.so"
            exit 1
        fi
    fi

    if [ -f "$INSTALL_DIR/wrappers/Cargo.toml" ]; then
        local checkout_version
        checkout_version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$INSTALL_DIR/wrappers/Cargo.toml" | head -n 1)"
        if [ -n "${WRAPPERS_VERSION:-}" ] && [ -n "$checkout_version" ] && [ "$checkout_version" != "$WRAPPERS_VERSION" ]; then
            log_error "Metadata version ${WRAPPERS_VERSION} does not match upstream checkout version ${checkout_version} in $INSTALL_DIR"
            exit 1
        fi

        if [ -d "$INSTALL_DIR/.git" ] && [ -n "${WRAPPERS_GIT_HEAD:-}" ] && [ "$WRAPPERS_GIT_HEAD" != "unknown" ]; then
            local checkout_head
            checkout_head="$(git -C "$INSTALL_DIR" rev-parse HEAD)"
            if [ "$checkout_head" != "$WRAPPERS_GIT_HEAD" ]; then
                log_error "Metadata revision ${WRAPPERS_GIT_HEAD} does not match upstream checkout revision ${checkout_head} in $INSTALL_DIR"
                exit 1
            fi
        fi
    fi

    local available_version
    available_version="$(psql_cmd -At -c "SELECT default_version FROM pg_available_extensions WHERE name = 'wrappers';" || true)"
    if [ -n "${WRAPPERS_VERSION:-}" ] && [ -n "$available_version" ] && [ "$available_version" != "$WRAPPERS_VERSION" ]; then
        log_error "Installed extension default version ${available_version} does not match metadata version ${WRAPPERS_VERSION}"
        exit 1
    fi

    local installed_version
    installed_version="$(psql_cmd -At -c "SELECT extversion FROM pg_extension WHERE extname = 'wrappers';" || true)"
    if [ -n "${WRAPPERS_VERSION:-}" ] && [ -n "$installed_version" ] && [ "$installed_version" != "$WRAPPERS_VERSION" ]; then
        log_error "Installed extension version ${installed_version} does not match metadata version ${WRAPPERS_VERSION}"
        exit 1
    fi

    log_info "Extension artifacts look present."
}

enable_extension() {
    log_info "Enabling wrappers extension in PostgreSQL..."
    psql_cmd <<'EOF'
CREATE EXTENSION IF NOT EXISTS wrappers;
SELECT * FROM pg_available_extensions WHERE name = 'wrappers';
EOF
    log_info "Wrappers extension enabled successfully"
}

registration_sql_for_fdw() {
    local fdw_name="$1"
    local entry parts wrapper_name handler_name validator_name
    for entry in "${FDW_REGISTRATIONS[@]}"; do
        IFS='|' read -r -a parts <<<"$entry"
        if [ "${parts[0]}" = "$fdw_name" ]; then
            wrapper_name="${parts[1]}"
            handler_name="${parts[2]}"
            validator_name="${parts[3]}"
            cat <<EOF

    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = '${wrapper_name}') THEN
        CREATE FOREIGN DATA WRAPPER ${wrapper_name}
            HANDLER ${handler_name}
            VALIDATOR ${validator_name};
    END IF;
EOF
            return 0
        fi
    done
    log_error "No registration metadata found for ${fdw_name}"
    exit 1
}

target_wrapper_names() {
    local wrapper_names=()
    local entry parts fdw_name

    if [ -n "$SELECTED_FDW" ]; then
        if is_native_fdw "$SELECTED_FDW"; then
            for entry in "${FDW_REGISTRATIONS[@]}"; do
                IFS='|' read -r -a parts <<<"$entry"
                if [ "${parts[0]}" = "$SELECTED_FDW" ]; then
                    wrapper_names+=("${parts[1]}")
                    break
                fi
            done
        else
            wrapper_names+=("wasm_wrapper")
        fi
    else
        for entry in "${FDW_REGISTRATIONS[@]}"; do
            IFS='|' read -r -a parts <<<"$entry"
            fdw_name="${parts[0]}"
            if is_native_fdw "$fdw_name"; then
                wrapper_names+=("${parts[1]}")
            fi
        done
        wrapper_names+=("wasm_wrapper")
    fi

    printf '%s\n' "${wrapper_names[@]}"
}

wrapper_exists() {
    local wrapper_name="$1"
    local escaped
    escaped="$(sql_quote "$wrapper_name")"
    [ "$(psql_cmd -At -c "SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = '${escaped}' LIMIT 1;")" = "1" ]
}

capture_wrapper_statuses() {
    local phase="$1"
    local wrapper_name

    if [ "$phase" = "before" ]; then
        REPORT_WRAPPERS=()
        REPORT_STATUSES=()
    fi

    while IFS= read -r wrapper_name; do
        [ -n "$wrapper_name" ] || continue
        if [ "$phase" = "before" ]; then
            REPORT_WRAPPERS+=("$wrapper_name")
            if wrapper_exists "$wrapper_name"; then
                REPORT_STATUSES+=("already_exists")
            else
                REPORT_STATUSES+=("missing")
            fi
        else
            local i
            for i in "${!REPORT_WRAPPERS[@]}"; do
                if [ "${REPORT_WRAPPERS[$i]}" = "$wrapper_name" ]; then
                    if wrapper_exists "$wrapper_name"; then
                        if [ "${REPORT_STATUSES[$i]}" = "missing" ]; then
                            REPORT_STATUSES[$i]="created_now"
                        else
                            REPORT_STATUSES[$i]="already_existed"
                        fi
                    else
                        REPORT_STATUSES[$i]="still_missing"
                    fi
                fi
            done
        fi
    done < <(target_wrapper_names)
}

report_wrapper_statuses() {
    local i
    local created=()
    local skipped=()
    local missing=()
    log_info "Wrapper registration status for this run:"
    for i in "${!REPORT_WRAPPERS[@]}"; do
        log_info "  ${REPORT_WRAPPERS[$i]}: ${REPORT_STATUSES[$i]}"
        case "${REPORT_STATUSES[$i]}" in
            created_now)
                created+=("${REPORT_WRAPPERS[$i]}")
                ;;
            already_existed|already_exists)
                skipped+=("${REPORT_WRAPPERS[$i]}")
                ;;
            still_missing|missing)
                missing+=("${REPORT_WRAPPERS[$i]}")
                ;;
        esac
    done
    if [ "${#created[@]}" -gt 0 ]; then
        log_info "Created this run: ${created[*]}"
    fi
    if [ "${#skipped[@]}" -gt 0 ]; then
        log_info "Skipped because already present: ${skipped[*]}"
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        log_warn "Still missing after registration attempt: ${missing[*]}"
    fi
}

lookup_wasm_package_metadata() {
    local fdw_name="$1"
    local entry parts
    for entry in "${WASM_PACKAGE_METADATA[@]}"; do
        IFS='|' read -r -a parts <<<"$entry"
        if [ "${parts[0]}" = "$fdw_name" ]; then
            printf '%s\n' "$entry"
            return 0
        fi
    done
    return 1
}

print_wasm_package_metadata() {
    local entry parts catalog_name
    if ! is_wasm_fdw "$SELECTED_FDW"; then
        log_error "--print-wasm-package only supports Wasm FDWs."
        exit 1
    fi
    if ! entry="$(lookup_wasm_package_metadata "$SELECTED_FDW")"; then
        log_error "No Wasm package metadata found for ${SELECTED_FDW}"
        exit 1
    fi
    IFS='|' read -r -a parts <<<"$entry"
    catalog_name="$(fdw_to_catalog_name "$SELECTED_FDW")"
    cat <<EOF
FDW: ${parts[0]}
Package Name: ${parts[1]}
Package Version: ${parts[2]}
Package URL: ${parts[3]}
Package Checksum: ${parts[4]}
Required Wrappers Version: ${parts[5]}

Sample SQL:
CREATE SERVER ${catalog_name}_server
  FOREIGN DATA WRAPPER wasm_wrapper
  OPTIONS (
    fdw_package_url '${parts[3]}',
    fdw_package_name '${parts[1]}',
    fdw_package_version '${parts[2]}',
    fdw_package_checksum '${parts[4]}'
  );
EOF
}

create_fdw_wrappers() {
    log_info "Creating Foreign Data Wrapper definitions..."
    local sql include_wasm_wrapper=false fdw_name
    local native_fdws_to_install=()

    capture_wrapper_statuses before

    if [ -n "$SELECTED_FDW" ]; then
        if is_native_fdw "$SELECTED_FDW"; then
            native_fdws_to_install=("$SELECTED_FDW")
        else
            include_wasm_wrapper=true
        fi
    else
        native_fdws_to_install=("${NATIVE_FDWS[@]}")
        include_wasm_wrapper=true
    fi

    sql="$(cat <<'EOF'
DO $$
BEGIN
EOF
)"

    for fdw_name in "${native_fdws_to_install[@]}"; do
        sql+="$(registration_sql_for_fdw "$fdw_name")"
    done

    if [ "$include_wasm_wrapper" = true ]; then
        sql+="$(cat <<'EOF'

    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'wasm_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER wasm_wrapper
            HANDLER wasm_fdw_handler
            VALIDATOR wasm_fdw_validator;
    END IF;
EOF
)"
    fi

    sql+="$(cat <<'EOF'
END $$;
EOF
)"

    printf '%s\n' "$sql" | psql_cmd -v ON_ERROR_STOP=1
    capture_wrapper_statuses after
    log_info "FDW wrappers created successfully"
    report_wrapper_statuses
}

print_available_wrappers() {
    log_info "Listing available FDW wrappers after installation..."
    psql_cmd <<'EOF'
SELECT fdw.fdwname AS wrapper_name,
       fdw.fdwowner::regrole AS owner
FROM pg_foreign_data_wrapper fdw
ORDER BY fdw.fdwname;
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --build-only)
                BUILD_ONLY=true
                shift
                ;;
            --install-only)
                INSTALL_ONLY=true
                shift
                ;;
            --fdw)
                SELECTED_FDW="${2:-}"
                shift 2
                ;;
            --pg-version)
                PG_VERSION="${2:-}"
                shift 2
                ;;
            --pg-user)
                PG_USER="${2:-}"
                shift 2
                ;;
            --pg-password)
                PG_PASSWORD="${2:-}"
                shift 2
                ;;
            --pg-host)
                PG_HOST="${2:-}"
                shift 2
                ;;
            --pg-port)
                PG_PORT="${2:-}"
                shift 2
                ;;
            --pg-database)
                PG_DATABASE="${2:-}"
                shift 2
                ;;
            --install-dir)
                INSTALL_DIR="${2:-}"
                shift 2
                ;;
            --repo)
                WRAPPERS_REPO="${2:-}"
                shift 2
                ;;
            --skip-system-deps)
                SKIP_SYSTEM_DEPS=true
                shift
                ;;
            --skip-pgrx-init)
                SKIP_PGRX_INIT=true
                shift
                ;;
            --refresh-metadata)
                REFRESH_METADATA=true
                shift
                ;;
            --print-wasm-package)
                PRINT_WASM_PACKAGE=true
                shift
                ;;
            --list)
                usage
                ;;
            --help)
                usage
                ;;
            *)
                log_error "Unknown option: $1"
                usage 1
                ;;
        esac
    done
}

main() {
    parse_args "$@"
    log_info "=========================================="
    log_info "Supabase Wrappers FDW Installation Script"
    log_info "Target: PostgreSQL ${PG_VERSION}"
    log_info "=========================================="

    validate_modes
    if [ "$PRINT_WASM_PACKAGE" = true ]; then
        validate_selected_fdw
        print_wasm_package_metadata
        exit 0
    fi
    check_dependencies

    if [ "$INSTALL_ONLY" = false ]; then
        if [ "$SKIP_SYSTEM_DEPS" = false ]; then
            install_system_dependencies
        else
            log_info "Skipping system dependency installation."
        fi
        clone_repository
        if [ "$REFRESH_METADATA" = true ]; then
            refresh_metadata
        fi
        validate_selected_fdw
        if [ "$SKIP_PGRX_INIT" = false ]; then
            install_pgrx
        else
            log_info "Skipping cargo-pgrx install/init."
        fi
        if [ -n "$SELECTED_FDW" ]; then
            build_fdw "$SELECTED_FDW"
        else
            build_all_fdws
        fi
    else
        validate_selected_fdw
        verify_installation_artifacts
    fi

    if [ "$BUILD_ONLY" = false ]; then
        enable_extension
        create_fdw_wrappers
        print_available_wrappers
        log_info "Installation complete."
        log_info "For Wasm wrappers, create servers with FOREIGN DATA WRAPPER wasm_wrapper and fdw_package_* options."
    else
        log_info "Build complete. Run without --build-only to register in PostgreSQL."
    fi
}

main "$@"
