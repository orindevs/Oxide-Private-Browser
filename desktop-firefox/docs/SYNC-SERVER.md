# Oxide Sync server (NAS / self-hosted)

Tiny server that stores **only encrypted blobs**. It cannot read
bookmarks, history or settings; encryption happens on device
(AES-256-GCM, passphrase-derived key) before anything is sent.

## API
- `GET /health` → `ok`
- `PUT /oxide-sync/blob` → store blob (optional `Authorization: Bearer <token>`)
- `GET /oxide-sync/blob` → return blob

## Docker
```yaml
services:
  oxide-sync:
    image: node:22-alpine
    command: node -e "const fs=require('fs'),http=require('http');http.createServer((q,r)=>{if(q.headers.authorization!=='Bearer '+process.env.TOKEN&&process.env.TOKEN){r.writeHead(401);return r.end()}if(q.url==='/health')return r.end('ok');if(q.method==='PUT'){let b='';q.on('data',c=>b+=c);q.on('end',()=>{fs.writeFileSync('/data/blob',b);r.end('stored')})}else if(q.method==='GET'){try{r.end(fs.readFileSync('/data/blob'))}catch{r.writeHead(404);r.end()}}else{r.writeHead(404);r.end()}}).listen(8787)"
    environment: [TOKEN=change-me]
    ports: ["8787:8787"]
    volumes: ["./oxide-sync-data:/data"]
```
Then in Oxide: Sync → NAS / self-hosted server → address
`http://nas.local:8787`, token, sync passphrase → Test server →
Send/Get encrypted sync. Use HTTPS (reverse proxy) outside your LAN.
