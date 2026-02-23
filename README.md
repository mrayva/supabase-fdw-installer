# Supabase Wrappers FDW Installation Script

A shell script to install all [Supabase Wrappers](https://github.com/supabase/wrappers) Foreign Data Wrappers (FDW) on your local PostgreSQL installation.

## Supported FDWs

### Native FDWs (compiled from Rust)
| FDW | Description | Read | Modify |
|-----|-------------|------|--------|
| Airtable | Airtable API | ✅ | ❌ |
| Auth0 | Auth0 | ✅ | ❌ |
| BigQuery | Google BigQuery | ✅ | ✅ |
| ClickHouse | ClickHouse | ✅ | ✅ |
| Cognito | AWS Cognito | ✅ | ❌ |
| DuckDB | DuckDB | ✅ | ❌ |
| Firebase | Google Firebase | ✅ | ❌ |
| Iceberg | Apache Iceberg | ✅ | ❌ |
| Logflare | Logflare | ✅ | ❌ |
| MS SQL | Microsoft SQL Server | ✅ | ❌ |
| Redis | Redis | ✅ | ❌ |
| S3 | AWS S3 | ✅ | ❌ |
| S3 Vectors | AWS S3 Vectors | ✅ | ✅ |
| Stripe | Stripe API | ✅ | ✅ |

### WASM FDWs (loaded dynamically via wasm_wrapper)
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
| Slack | Slack |
| Snowflake | Snowflake data warehouse |

## Prerequisites

- PostgreSQL 18 (with development headers)
- Rust toolchain (rustc, cargo)
- Git
- Build tools (gcc, make, etc.)

## Installation

```bash
# Clone this repository
git clone https://github.com/YOUR_USERNAME/supabase-fdw-installer.git
cd supabase-fdw-installer

# Make the script executable
chmod +x install_supabase_fdw.sh

# Run the installation
./install_supabase_fdw.sh
```

## Usage

```bash
# Install all FDWs (default)
./install_supabase_fdw.sh

# Install a specific FDW only
./install_supabase_fdw.sh --fdw stripe_fdw

# Build only (don't enable in PostgreSQL)
./install_supabase_fdw.sh --build-only

# Install only (assumes already built)
./install_supabase_fdw.sh --install-only

# List available FDWs
./install_supabase_fdw.sh --list
```

## Configuration

Edit the script to change PostgreSQL connection settings:

```bash
PG_USER="postgres"
PG_PASSWORD="postgres"
PG_HOST="localhost"
PG_PORT="5432"
PG_DATABASE="postgres"
```

## Example Usage

After installation, create a foreign server and table:

```sql
-- Enable the wrappers extension
CREATE EXTENSION IF NOT EXISTS wrappers;

-- Create a Stripe server
CREATE SERVER stripe_server
  FOREIGN DATA WRAPPER stripe_wrapper
  OPTIONS (api_key 'sk_test_xxx');

-- Create a foreign table for Stripe customers
CREATE FOREIGN TABLE stripe_customers (
  id text,
  email text,
  name text
) SERVER stripe_server
  OPTIONS (object 'customers');

-- Query Stripe data directly from PostgreSQL!
SELECT * FROM stripe_customers;
```

## Documentation

- [Supabase Wrappers Documentation](https://fdw.dev/)
- [Supabase Wrappers GitHub](https://github.com/supabase/wrappers)

## License

MIT
