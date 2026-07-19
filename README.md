# Supabase Wrappers FDW Installation Script

A shell-based installer for [Supabase Wrappers](https://github.com/supabase/wrappers) on local PostgreSQL, with support for scoped installs, lighter repeat runs, and a smoke test.

## Supported FDWs

### Native FDWs
| FDW | Description | Read | Modify |
|-----|-------------|------|--------|
| Airtable | Airtable API | ✅ | ❌ |
| Auth0 | Auth0 | ✅ | ❌ |
| BigQuery | Google BigQuery | ✅ | ✅ |
| ClickHouse | ClickHouse | ✅ | ✅ |
| Cognito | AWS Cognito | ✅ | ❌ |
| DynamoDB | AWS DynamoDB | ✅ | ✅ |
| DuckDB | DuckDB | ✅ | ❌ |
| Firebase | Google Firebase | ✅ | ❌ |
| Iceberg | Apache Iceberg | ✅ | ❌ |
| Logflare | Logflare | ✅ | ❌ |
| MS SQL | Microsoft SQL Server | ✅ | ❌ |
| MongoDB | MongoDB | ✅ | ✅ |
| MySQL | MySQL | ✅ | ✅ |
| Redis | Redis | ✅ | ❌ |
| S3 | AWS S3 | ✅ | ❌ |
| S3 Vectors | AWS S3 Vectors | ✅ | ✅ |
| Stripe | Stripe API | ✅ | ✅ |

### Wasm FDWs
| FDW | Description |
|-----|-------------|
| Cal.com | Cal.com scheduling |
| Calendly | Calendly |
| Clerk | Clerk authentication |
| Cloudflare D1 | Cloudflare D1 database |
| HubSpot | HubSpot CRM |
| Infura | Infura blockchain data |
| Notion | Notion |
| OpenAPI | Any OpenAPI 3.0+ REST API |
| Orb | Orb billing |
| Paddle | Paddle payments |
| Shopify | Shopify |
| Slack | Slack |
| Snowflake | Snowflake data warehouse |

## Prerequisites

- PostgreSQL with development headers
- Rust 1.88 or newer (`rustc`, `cargo`)
- Git
- Build tools (`gcc`, `make`, etc.)

## Installation

```bash
git clone https://github.com/mrayva/supabase-fdw-installer.git
cd supabase-fdw-installer
chmod +x install_supabase_fdw.sh smoke_test.sh
```

## Usage

```bash
# Install all supported wrappers and register them in PostgreSQL
./install_supabase_fdw.sh

# Build and register just one FDW
./install_supabase_fdw.sh --fdw stripe_fdw

# Build only
./install_supabase_fdw.sh --build-only --fdw stripe_fdw

# Register only, assuming binaries are already installed
./install_supabase_fdw.sh --install-only --fdw stripe_fdw

# Skip system package installation on a prepared machine
./install_supabase_fdw.sh --skip-system-deps --fdw stripe_fdw

# Skip cargo-pgrx install/init on a prepared machine
./install_supabase_fdw.sh --skip-pgrx-init --fdw stripe_fdw

# Refresh the local metadata snapshot from the upstream checkout
./install_supabase_fdw.sh --refresh-metadata --fdw stripe_fdw

# Print latest Wasm package metadata and a sample CREATE SERVER snippet
./install_supabase_fdw.sh --fdw shopify_fdw --print-wasm-package

# Show supported FDWs
./install_supabase_fdw.sh --list
```

## Configuration

The installer supports both flags and environment variables.

```bash
export PG_USER=postgres
export PG_PASSWORD=postgres
export PG_HOST=localhost
export PG_PORT=5432
export PG_DATABASE=postgres
export PG_VERSION=18
export INSTALL_DIR="$HOME/supabase-wrappers"
# Optional override; normally generated from upstream metadata
export PGRX_VERSION=0.16.1
```

Equivalent CLI flags:

```bash
./install_supabase_fdw.sh \
  --pg-user postgres \
  --pg-password postgres \
  --pg-host localhost \
  --pg-port 5432 \
  --pg-database postgres \
  --pg-version 18 \
  --install-dir "$HOME/supabase-wrappers"
```

## Notes

- `--fdw <name>` scopes both the build step and the PostgreSQL registration step.
- Wasm selections such as `shopify_fdw` build and register the shared `wasm_wrapper` runtime. Individual Wasm integrations are configured later with `CREATE SERVER ... FOREIGN DATA WRAPPER wasm_wrapper` and `fdw_package_*` options.
- `--install-only` now verifies that the PostgreSQL extension artifacts already exist before running any SQL.
- Native FDW features, Wasm FDW names, and native handler/validator registrations are now generated from an upstream `supabase/wrappers` checkout and stored in [wrappers_metadata.sh](/home/mrayva/wrappers-script/wrappers_metadata.sh).
- The required Rust and cargo-pgrx versions are generated from upstream Cargo manifests; local overrides remain available through `PGRX_VERSION`.
- Native registration extraction prefers upstream `tests.rs` files and falls back to upstream FDW `README.md` files if the test layout changes.
- Wasm package URL, package name, version, checksum, and required wrappers version are generated from upstream catalog docs and can be printed with `--print-wasm-package`.
- Installer output now reports wrapper registration status for the current run and summarizes which wrappers were created, skipped because they already existed, or are still missing.

## Metadata Generation

Regenerate the metadata snapshot manually:

```bash
python3 ./generate_wrappers_metadata.py \
  --wrappers-root "$HOME/supabase-wrappers" \
  --output ./wrappers_metadata.sh
```

Or let the installer refresh it after syncing the upstream repo:

```bash
./install_supabase_fdw.sh --refresh-metadata --fdw stripe_fdw
```

Print the current metadata for a Wasm wrapper:

```bash
./install_supabase_fdw.sh --fdw gravatar_fdw --print-wasm-package
```

## Example SQL

Stripe server:

```sql
CREATE SERVER stripe_server
  FOREIGN DATA WRAPPER stripe_wrapper
  OPTIONS (api_key 'sk_test_xxx');
```

Stripe foreign table:

```sql
CREATE FOREIGN TABLE stripe_customers (
  id text,
  email text,
  name text
) SERVER stripe_server
  OPTIONS (object 'customers');
```

Shopify Wasm server:

```sql
CREATE SERVER shopify_server
  FOREIGN DATA WRAPPER wasm_wrapper
  OPTIONS (
    fdw_package_url 'https://github.com/supabase/wrappers/releases/download/wasm_shopify_fdw_v0.1.0/shopify_fdw.wasm',
    fdw_package_name 'supabase:shopify-fdw',
    fdw_package_version '0.1.0',
    fdw_package_checksum '96ff21191d46f60cddca7ee456b6f6ddf206602d63b8a0e97243a2a8d1303166',
    shop 'your-shop-name',
    access_token 'your-token'
  );
```

## Smoke Test

The smoke test validates that PostgreSQL accepts a minimal Stripe server and foreign table definition.

```bash
# Reuse an existing install
./smoke_test.sh

# Run the installer first, then smoke test
RUN_INSTALL=true ./smoke_test.sh

# Keep the test objects instead of dropping them on exit
KEEP_OBJECTS=true ./smoke_test.sh
```

## Documentation

- [Supabase Wrappers Documentation](https://fdw.dev/)
- [Supabase Wrappers GitHub](https://github.com/supabase/wrappers)

## License

MIT
