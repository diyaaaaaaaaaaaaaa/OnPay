// TEST ONLY. Not part of the app or the server. Delete this folder after testing.
//
// Sits between the phone and the server so that a payment's reply can be lost.
//   phone --adb reverse--> this proxy (4001) --> server (4000)
//
// Run:  node tools/test-only-lose-reply/proxy.js
// Then type a mode and press Enter:
//   normal  pass everything through
//   lose    the server takes the next payment, the phone gets no answer, then offline
//   block   the next payment never reaches the server, then offline
//   offline drop everything
'use strict';
const http = require('http');

const listenPort = Number(process.argv[2] || 4001);
const serverPort = Number(process.argv[3] || 4000);
let mode = 'normal';

const say = (text) => console.log(`[TEST PROXY] ${text}`);
const isPayment = (req) => req.method === 'POST' && req.url.split('?')[0] === '/api/transactions';

const server = http.createServer((req, res) => {
  const drop = () => req.socket.destroy();

  if (mode === 'offline') return drop();
  if (mode === 'block' && isPayment(req)) {
    mode = 'offline';
    say('payment dropped BEFORE the server. Now offline; type "normal" to reconnect.');
    return drop();
  }
  const lose = mode === 'lose' && isPayment(req);
  // Set at once, so nothing else gets through while the server is answering.
  if (lose) mode = 'offline';

  const upstream = http.request(
    { host: '127.0.0.1', port: serverPort, method: req.method, path: req.url, headers: req.headers },
    (reply) => {
      if (lose) {
        reply.resume();
        reply.on('end', () => {
          say(`server answered ${reply.statusCode}; reply thrown away. Now offline; type "normal" to reconnect.`);
          drop();
        });
        return;
      }
      res.writeHead(reply.statusCode, reply.headers);
      reply.pipe(res);
    },
  );
  upstream.on('error', (error) => {
    say(`cannot reach the server on port ${serverPort}: ${error.code}`);
    drop();
  });
  req.pipe(upstream);
});

server.listen(listenPort, '127.0.0.1', () => {
  say(`listening on ${listenPort}, forwarding to ${serverPort}. Mode: ${mode}`);
});

process.stdin.on('data', (data) => {
  const wanted = data.toString().trim().toLowerCase();
  if (!wanted) return; // Windows can send the line break on its own.
  if (!['normal', 'lose', 'block', 'offline'].includes(wanted)) {
    say('type normal, lose, block or offline');
    return;
  }
  mode = wanted;
  say(`mode: ${mode}`);
});
