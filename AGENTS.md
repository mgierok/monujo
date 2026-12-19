# Agent instructions

## Database

Read the [Monujo database guide](docs/DATABASE.md) before working with the database.

Use the `monujo` MCP server for live database reads. It connects as `monujo_ro`. Use `get_schema_info` to inspect unfamiliar tables and `query_database` for read-only SQL. Select only the columns needed and set a result limit when exploring data.

Keep database access through MCP read-only. Use catalog queries to verify permissions without attempting a write. If the MCP server is unavailable, report the blocker and use the database guide and repository schema for any work that can continue offline.

Update `docs/DATABASE.md` in the same change whenever you modify the database schema, including through a migration. Keep the guide focused on the current database schema and behavior. Describe tables, views, functions, triggers, constraints, relationships, calculations, and practical guidance for querying and working with them. When preparing a schema change, describe the resulting schema directly and replace obsolete descriptions.

Exclude migration filenames, links to migration files, migration history and status, deployment steps, descriptions of previous schema versions, and one-off data repair procedures from `docs/DATABASE.md`. Keep those details in their respective migration files or other task-specific documentation.

Treat `db/schema.dump.sql` as a generated snapshot of the database schema. Do not edit or regenerate it while preparing schema changes or migrations. Generate a fresh dump from the database only after the schema changes have been applied and approved by the user.
