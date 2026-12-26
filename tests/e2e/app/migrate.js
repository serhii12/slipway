const fs = require("fs"); const { Client } = require("pg");
(async () => {
  const c = new Client({ connectionString: process.env.DATABASE_URL }); await c.connect();
  await c.query("SELECT pg_advisory_lock(1)");
  // The serving role has no DDL, so create the table only when it is missing.
  if (!(await c.query("SELECT to_regclass('public.schema_migrations') t")).rows[0].t) await c.query("CREATE TABLE IF NOT EXISTS schema_migrations (id bigint PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())");
  const done = new Set((await c.query("SELECT id::text FROM schema_migrations")).rows.map(r => r.id));
  for (const f of fs.readdirSync("migrations").sort()) {
    const id = String(parseInt(f, 10)); if (done.has(id)) continue;
    await c.query("BEGIN"); await c.query(fs.readFileSync("migrations/" + f, "utf8"));
    await c.query("INSERT INTO schema_migrations(id) VALUES ($1)", [id]); await c.query("COMMIT"); console.log("applied", f);
  }
  await c.end();
})().catch(e => { console.error("migrate:", e.message); process.exit(1); });
