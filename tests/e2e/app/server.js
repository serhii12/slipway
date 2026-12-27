const http = require("http"); const { Pool } = require("pg");
const pool = new Pool({ connectionString: process.env.DATABASE_URL, max: 5 });
pool.on("error", e => console.error("pool:", e.message));
const s = http.createServer(async (q, r) => {
  try {
    if (q.url === "/version.json") return r.end(JSON.stringify({ sha: process.env.GIT_SHA }));
    if (q.url === "/up") { await pool.query("SELECT count(*) FROM items"); return r.end("ok"); }
    if (q.url === "/add") { const x = await pool.query("INSERT INTO items(name) VALUES ('x') RETURNING id"); return r.end(String(x.rows[0].id)); }
    if (q.url === "/count") { const x = await pool.query("SELECT count(*) FROM items"); return r.end(x.rows[0].count); }
    r.statusCode = 404; r.end();
  } catch (e) { console.error(e.message); r.statusCode = 503; r.end(e.message); }
});
s.listen(process.env.PORT || 3000); process.on("SIGTERM", () => s.close(() => process.exit(0)));
