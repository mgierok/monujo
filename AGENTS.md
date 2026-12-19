# Agent instructions

## Database

Read the [Monujo database guide](docs/DATABASE.md) before working with the database.

Use the `monujo` MCP server for live database reads. It connects as `monujo_ro`. Use `get_schema_info` to inspect unfamiliar tables and `query_database` for read-only SQL. Select only the columns needed and set a result limit when exploring data.

Keep database access through MCP read-only. Use catalog queries to verify permissions without attempting a write. If the MCP server is unavailable, report the blocker and use the database guide and repository schema for any work that can continue offline.

Whenever you modify the database schema (including through a migration), change its behavior, or change how the application interacts with the database, update `docs/DATABASE.md` in the same change using the [monujo-database-docs skill](.agents/skills/monujo-database-docs/SKILL.md).

Treat `db/schema.dump.sql` as a generated snapshot of the database schema. Do not edit or regenerate it while preparing schema changes or migrations. Generate a fresh dump from the database only after the schema changes have been applied and approved by the user.
