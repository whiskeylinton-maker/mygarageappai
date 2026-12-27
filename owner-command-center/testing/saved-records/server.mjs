// Runs a built site folder with its REAL server code on http://localhost:4610 against the drivemetrik-test project.
// node server.mjs <built folder>   needs SUPABASE_URL and SUPABASE_ANON_KEY of drivemetrik-test in the environment. Refuses the live project.
import http from 'node:http'; import fs from 'node:fs'; import path from 'node:path';
const root = path.resolve(process.argv[2]); if (!/rtzlcizqmphfykwsswxj/.test(process.env.SUPABASE_URL || '')) throw new Error('drivemetrik-test only');
const mod = {}; const load = (n) => (mod[n] ||= import('file://' + root + '/api/' + n + '.js').then((m) => m.default));
http.createServer(async (req, res) => { const u = new URL(req.url, 'http://x'); let b = ''; for await (const c of req) b += c; req.query = Object.fromEntries(u.searchParams); try { req.body = JSON.parse(b || '{}'); } catch { req.body = {}; }
  res.status = (c) => { res.statusCode = c; return res; }; res.json = (o) => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify(o)); return res; }; res.send = (o) => { res.end(o); return res; };
  try { if (u.pathname.startsWith('/api/')) { let n = u.pathname.slice(5); if (n.startsWith('auth/')) { req.query.action = n.slice(5); n = 'auth/[action]'; } if (!fs.existsSync(root + '/api/' + n + '.js')) return res.status(404).json({ error: 'no route' }); return await (await load(n))(req, res); }
    const f = path.join(root, 'public', u.pathname === '/' ? 'index.html' : path.normalize(u.pathname)); if (!f.startsWith(root) || !fs.existsSync(f)) return res.status(404).end(); res.setHeader('content-type', f.endsWith('.js') ? 'text/javascript' : 'text/html; charset=utf-8'); res.end(fs.readFileSync(f));
  } catch (e) { console.error(e); if (!res.headersSent) res.status(500).json({ error: e.message }); } }).listen(4610, () => console.log('up'));
