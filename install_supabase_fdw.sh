#!/bin/bash
#
# Supabase Wrappers FDW Installation Script
# Installs Foreign Data Wrappers for PostgreSQL 18
#
# Usage: ./install_supabase_fdw.sh [--build-only] [--install-only] [--fdw <fdw_name>]
#
# PostgreSQL credentials (modify as needed):
PG_USER="postgres"
PG_PASSWORD="postgres"
PG_HOST="localhost"
PG_PORT="5432"
PG_DATABASE="postgres"

# Configuration
WRAPPERS_REPO="https://github.com/supabase/wrappers.git"
INSTALL_DIR="${HOME}/supabase-wrappers"
PG_VERSION="18"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Native FDWs (built from Rust source)
NATIVE_FDWS=(
    "airtable_fdw"
    "auth0_fdw"
    "bigquery_fdw"
    "clickhouse_fdw"
    "cognito_fdw"
    "duckdb_fdw"
    "firebase_fdw"
    "iceberg_fdw"
    "logflare_fdw"
    "mssql_fdw"
    "redis_fdw"
    "s3_fdw"
    "s3vectors_fdw"
    "stripe_fdw"
)

# WASM FDWs (loaded dynamically, no compile needed)
WASM_FDWS=(
    "cal_fdw"
    "calendly_fdw"
    "cfd1_fdw"       # Cloudflare D1
    "clerk_fdw"
    "hubspot_fdw"
    "infura_fdw"
    "notion_fdw"
    "openapi_fdw"
    "orb_fdw"
    "paddle_fdw"
    "slack_fdw"
    "snowflake_fdw"
)

# Default: install all FDWs
SELECTED_FDW=""
BUILD_ONLY=false
INSTALL_ONLY=false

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
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  --build-only         Only build, don't install to PostgreSQL"
    echo "  --install-only       Only install (assumes already built)"
    echo "  --fdw <name>         Install specific FDW (e.g., stripe_fdw, bigquery_fdw)"
    echo "  --list               List all available FDWs"
    echo "  --help               Show this help message"
    echo ""
    echo "Available Native FDWs (require compilation):"
    for fdw in "${NATIVE_FDWS[@]}"; do
        echo "  - $fdw"
    done
    echo ""
    echo "Available WASM FDWs (no compilation needed):"
    for fdw in "${WASM_FDWS[@]}"; do
        echo "  - $fdw"
    done
    exit 0
}

check_dependencies() {
    log_info "Checking dependencies..."

    # Check for Rust
    if ! command -v rustc &> /dev/null; then
        log_error "Rust is not installed. Please install Rust first:"
        echo "  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
        exit 1
    fi

    # Check for cargo
    if ! command -v cargo &> /dev/null; then
        log_error "Cargo is not installed. Please install Rust/Cargo first."
        exit 1
    fi

    # Check for pg_config
    if ! command -v pg_config &> /dev/null; then
        log_error "pg_config not found. Please ensure PostgreSQL development packages are installed."
        echo "  Ubuntu/Debian: sudo apt install postgresql-server-dev-${PG_VERSION}"
        echo "  RHEL/Fedora: sudo dnf install postgresql${PG_VERSION}-devel"
        exit 1
    fi

    # Verify PostgreSQL version
    local pg_version_output
    pg_version_output=$(pg_config --version)
    if [[ ! "$pg_version_output" =~ "PostgreSQL ${PG_VERSION}" ]]; then
        log_warn "pg_config reports: $pg_version_output"
        log_warn "Expected PostgreSQL ${PG_VERSION}. Proceeding anyway..."
    fi

    # Check for git
    if ! command -v git &> /dev/null; then
        log_error "Git is not installed. Please install git first."
        exit 1
    fi

    # Check for psql
    if ! command -v psql &> /dev/null; then
        log_warn "psql not found. Won't be able to enable extensions in database."
    fi

    log_info "All dependencies satisfied."
}

install_pgrx() {
    log_info "Installing/updating pgrx (PostgreSQL extension framework)..."

    # Install pgrx CLI with specific version matching Cargo.toml
    cargo install cargo-pgrx --version "=0.16.1" --locked

    # Initialize pgrx for the target PostgreSQL version
    log_info "Initializing pgrx for PostgreSQL ${PG_VERSION}..."
    cargo pgrx init --pg${PG_VERSION} "$(pg_config --bindir)/pg_config"
}

install_system_dependencies() {
    log_info "Installing system dependencies..."

    if command -v apt-get &> /dev/null; then
        # Debian/Ubuntu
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
    elif command -v dnf &> /dev/null; then
        # RHEL/Fedora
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
    elif command -v yum &> /dev/null; then
        # Older RHEL/CentOS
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
        log_warn "Unknown package manager. Please install build dependencies manually."
    fi
}

clone_repository() {
    log_info "Cloning Supabase Wrappers repository..."

    if [ -d "$INSTALL_DIR" ]; then
        log_info "Repository already exists. Pulling latest changes..."
        cd "$INSTALL_DIR" || exit 1
        git pull origin main
    else
        git clone "$WRAPPERS_REPO" "$INSTALL_DIR"
        cd "$INSTALL_DIR" || exit 1
    fi
}

build_fdw() {
    local fdw_name="$1"
    log_info "Building ${fdw_name} for PostgreSQL ${PG_VERSION}..."

    cd "$INSTALL_DIR/wrappers" || exit 1

    # Build with the specific FDW feature and PostgreSQL version
    # Use sudo with preserved environment variables for cargo/pgrx
    sudo CARGO_HOME="$HOME/.cargo" RUSTUP_HOME="$HOME/.rustup" PGRX_HOME="$HOME/.pgrx" \
        "$HOME/.cargo/bin/cargo" pgrx install \
        --pg-config "$(pg_config --bindir)/pg_config" \
        --features "pg${PG_VERSION},${fdw_name}" \
        --release

    if [ $? -eq 0 ]; then
        log_info "Successfully built and installed ${fdw_name}"
        return 0
    else
        log_error "Failed to build ${fdw_name}"
        return 1
    fi
}

build_all_native_fdws() {
    log_info "Building all native FDWs..."

    cd "$INSTALL_DIR/wrappers" || exit 1

    # Build with all native FDWs at once (more efficient)
    # Use sudo with preserved environment variables for cargo/pgrx
    sudo CARGO_HOME="$HOME/.cargo" RUSTUP_HOME="$HOME/.rustup" PGRX_HOME="$HOME/.pgrx" \
        "$HOME/.cargo/bin/cargo" pgrx install \
        --pg-config "$(pg_config --bindir)/pg_config" \
        --features "pg${PG_VERSION},native_fdws,wasm_fdw" \
        --release

    if [ $? -eq 0 ]; then
        log_info "Successfully built and installed all native FDWs"
        return 0
    else
        log_error "Failed to build native FDWs"
        return 1
    fi
}

enable_extension() {
    log_info "Enabling wrappers extension in PostgreSQL..."

    export PGPASSWORD="$PG_PASSWORD"
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" <<EOF
-- Create the wrappers extension
CREATE EXTENSION IF NOT EXISTS wrappers;

-- Verify installation
SELECT * FROM pg_available_extensions WHERE name = 'wrappers';
EOF

    if [ $? -eq 0 ]; then
        log_info "Wrappers extension enabled successfully"
    else
        log_error "Failed to enable wrappers extension"
        return 1
    fi
}

create_fdw_wrappers() {
    log_info "Creating Foreign Data Wrapper definitions..."

    export PGPASSWORD="$PG_PASSWORD"
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" <<'EOF'
-- Create all native FDW wrappers (ignore errors if already exist)

DO $$
BEGIN
    -- Stripe FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'stripe_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER stripe_wrapper
            HANDLER stripe_fdw_handler
            VALIDATOR stripe_fdw_validator;
    END IF;

    -- BigQuery FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'bigquery_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER bigquery_wrapper
            HANDLER big_query_fdw_handler
            VALIDATOR big_query_fdw_validator;
    END IF;

    -- ClickHouse FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'clickhouse_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER clickhouse_wrapper
            HANDLER click_house_fdw_handler
            VALIDATOR click_house_fdw_validator;
    END IF;

    -- Firebase FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'firebase_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER firebase_wrapper
            HANDLER firebase_fdw_handler
            VALIDATOR firebase_fdw_validator;
    END IF;

    -- S3 FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 's3_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER s3_wrapper
            HANDLER s3_fdw_handler
            VALIDATOR s3_fdw_validator;
    END IF;

    -- S3 Vectors FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 's3_vectors_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER s3_vectors_wrapper
            HANDLER s3_vectors_fdw_handler
            VALIDATOR s3_vectors_fdw_validator;
    END IF;

    -- Airtable FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'airtable_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER airtable_wrapper
            HANDLER airtable_fdw_handler
            VALIDATOR airtable_fdw_validator;
    END IF;

    -- Auth0 FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'auth0_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER auth0_wrapper
            HANDLER auth0_fdw_handler
            VALIDATOR auth0_fdw_validator;
    END IF;

    -- Cognito FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'cognito_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER cognito_wrapper
            HANDLER cognito_fdw_handler
            VALIDATOR cognito_fdw_validator;
    END IF;

    -- Logflare FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'logflare_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER logflare_wrapper
            HANDLER logflare_fdw_handler
            VALIDATOR logflare_fdw_validator;
    END IF;

    -- MS SQL Server FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'mssql_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER mssql_wrapper
            HANDLER mssql_fdw_handler
            VALIDATOR mssql_fdw_validator;
    END IF;

    -- Redis FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'redis_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER redis_wrapper
            HANDLER redis_fdw_handler
            VALIDATOR redis_fdw_validator;
    END IF;

    -- DuckDB FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'duckdb_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER duckdb_wrapper
            HANDLER duckdb_fdw_handler
            VALIDATOR duckdb_fdw_validator;
    END IF;

    -- Apache Iceberg FDW
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'iceberg_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER iceberg_wrapper
            HANDLER iceberg_fdw_handler
            VALIDATOR iceberg_fdw_validator;
    END IF;

    -- WASM FDW (for loading dynamic Wasm wrappers like Stripe, Snowflake, etc.)
    IF NOT EXISTS (SELECT 1 FROM pg_foreign_data_wrapper WHERE fdwname = 'wasm_wrapper') THEN
        CREATE FOREIGN DATA WRAPPER wasm_wrapper
            HANDLER wasm_fdw_handler
            VALIDATOR wasm_fdw_validator;
    END IF;
END $$;

SELECT 'All FDW wrappers created successfully.' as message;
EOF

    if [ $? -eq 0 ]; then
        log_info "FDW wrappers created successfully"
    else
        log_warn "Some FDW wrappers may have failed to create"
    fi
}

create_sample_servers() {
    log_info "Creating sample foreign server configurations..."

    export PGPASSWORD="$PG_PASSWORD"
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" <<'EOF'
-- Sample Stripe FDW Server (replace with actual API key)
-- CREATE SERVER stripe_server
--   FOREIGN DATA WRAPPER stripe_wrapper
--   OPTIONS (
--     api_key 'sk_test_xxx'
--   );

-- Sample BigQuery FDW Server (replace with actual credentials)
-- CREATE SERVER bigquery_server
--   FOREIGN DATA WRAPPER bigquery_wrapper
--   OPTIONS (
--     sa_key '{"type": "service_account", ...}',
--     project_id 'your-project-id',
--     dataset_id 'your-dataset-id'
--   );

-- Sample S3 FDW Server
-- CREATE SERVER s3_server
--   FOREIGN DATA WRAPPER s3_wrapper
--   OPTIONS (
--     aws_access_key_id 'xxx',
--     aws_secret_access_key 'xxx',
--     aws_region 'us-east-1'
--   );

-- Sample ClickHouse FDW Server
-- CREATE SERVER clickhouse_server
--   FOREIGN DATA WRAPPER clickhouse_wrapper
--   OPTIONS (
--     conn_string 'tcp://default:password@localhost:9000/default'
--   );

-- Sample Redis FDW Server
-- CREATE SERVER redis_server
--   FOREIGN DATA WRAPPER redis_wrapper
--   OPTIONS (
--     conn_string 'redis://localhost:6379'
--   );

SELECT 'Sample server configurations created (commented out). Edit to enable.' as message;
EOF
}

print_available_wrappers() {
    log_info "Listing available FDW wrappers after installation..."

    export PGPASSWORD="$PG_PASSWORD"
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" <<EOF
-- List all available foreign data wrappers
SELECT fdw.fdwname as wrapper_name,
       fdw.fdwowner::regrole as owner
FROM pg_foreign_data_wrapper fdw
ORDER BY fdw.fdwname;
EOF
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --build-only)
            BUILD_ONLY=true
            shift
            ;;
        --install-only)
            INSTALL_ONLY=true
            shift
            ;;
        --fdw)
            SELECTED_FDW="$2"
            shift 2
            ;;
        --list)
            usage
            ;;
        --help)
            usage
            ;;
        *)
            log_error "Unknown option: $1"
            usage
            ;;
    esac
done

# Main installation flow
main() {
    log_info "=========================================="
    log_info "Supabase Wrappers FDW Installation Script"
    log_info "Target: PostgreSQL ${PG_VERSION}"
    log_info "=========================================="

    if [ "$INSTALL_ONLY" = false ]; then
        check_dependencies
        install_system_dependencies
        install_pgrx
        clone_repository

        if [ -n "$SELECTED_FDW" ]; then
            # Build specific FDW
            build_fdw "$SELECTED_FDW"
        else
            # Build all native FDWs
            build_all_native_fdws
        fi
    fi

    if [ "$BUILD_ONLY" = false ]; then
        enable_extension
        create_fdw_wrappers
        print_available_wrappers
        log_info ""
        log_info "=========================================="
        log_info "Installation complete!"
        log_info "=========================================="
        log_info ""
        log_info "Next steps:"
        log_info "1. Create a foreign server for your data source"
        log_info "2. Create foreign tables to query external data"
        log_info ""
        log_info "Example (Stripe):"
        log_info "  CREATE SERVER stripe_server"
        log_info "    FOREIGN DATA WRAPPER stripe_wrapper"
        log_info "    OPTIONS (api_key 'sk_test_xxx');"
        log_info ""
        log_info "  CREATE FOREIGN TABLE stripe_customers ("
        log_info "    id text,"
        log_info "    email text,"
        log_info "    name text"
        log_info "  ) SERVER stripe_server"
        log_info "    OPTIONS (object 'customers');"
        log_info ""
        log_info "Documentation: https://fdw.dev/"
    else
        log_info ""
        log_info "Build complete! Run without --build-only to install."
    fi
}

main
