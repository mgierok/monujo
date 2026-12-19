---
name: monujo-database-docs
description: Write or update Monujo's docs/DATABASE.md, including updates required by database schema or behavior changes.
---

# Monujo database documentation

Maintain `docs/DATABASE.md` as a reference to the current database schema and behavior.

- Update the guide in the same change whenever the database schema changes, including through a migration. Describe the resulting schema directly and replace obsolete descriptions.
- Read the existing guide and inspect the relevant schema definitions in `db/schema.dump.sql`. Use the live database through the read-only Monujo MCP tools when verifying existing behavior. For a schema change that is not yet applied, use the proposed SQL definitions to document the resulting behavior. Consult `repository.go` when describing how the application uses the database.
- Describe the tables, views, functions, triggers, constraints, relationships, calculations, and practical guidance for querying and working with them. Use the actual object and column names.
- Exclude migration filenames, links to migration files, migration history and status, deployment steps, descriptions of previous schema versions, and one-off data repair procedures. Keep those details in their respective migration files or other task-specific documentation.
- Preserve the guide's established English language and structure. Verify the descriptions against the relevant schema and application code before completing the update.
