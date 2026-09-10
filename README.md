# c3-file-exchange

Two folder file exchange with two accounts, on Render.

## Live

    https://c3-file-exchange.onrender.com
    service srv-dahbv0ijnfac7396bt50, Oakmorelabs workspace, starter plan, 10 GB disk

## It is not SFTP, and it cannot be

Render web services accept HTTP and HTTPS only, on a single public port. Ports other
than that one are reachable on the private network and nowhere else, so port 22
cannot be published and an SSH or SFTP daemon cannot be reached from the internet.
That is a platform constraint, not a configuration one.

This is WebDAV over HTTPS instead. It gives the same two folders and the same two
accounts and it scripts with curl.

## Render's edge strips the WebDAV verbs, so it does not mount as a drive

Measured against the live service 10 September 2026. PROPFIND, MKCOL, MOVE and COPY
all come back 405 with an empty body, `server: cloudflare` and NO
`x-render-origin-server` header, so they are refused at the edge and never reach the
app. OPTIONS does reach the origin and correctly advertises
`allow: OPTIONS, HEAD, GET, PROPFIND, DELETE, COPY, MOVE, PROPPATCH, LOCK, UNLOCK`
and `dav: 1,2`, which is what makes this confusing: the server supports WebDAV in
full and Cloudflare in front of Render will not pass the requests.

What that leaves working on Render:

- browser sign-in, directory listing and upload
- GET, PUT, DELETE by curl or any HTTP client
- the per-account permissions, verified live

What does not work on Render:

- mounting as a drive in Finder or Windows Explorer, which needs PROPFIND
- rclone's webdav backend, same reason
- SFTP, which the platform cannot carry at all

If either drive mounting or the SFTP protocol is actually required, this has to move
to a host that allows raw TCP and does not sit behind an edge that filters methods.

## Shares and accounts

| Share          | admin          | bm101          |
| -------------- | -------------- | -------------- |
| `/censusfiles` | read and write | read and write |
| `/results`     | read and write | read only      |

Passwords come from the environment. The service refuses to start if either is
missing, if either is under twelve characters, or if the two are the same.

## The write guard, and why it must not be removed

wsgidav's simple domain controller accepts `"roles": ["readonly"]` on a user and
then ignores it. Tested 10 September 2026: with readonly declared for bm101 on
`/results`, a PUT returned 201 and a DELETE returned 204. Read only in wsgidav is a
property of a provider, which is per share, so two accounts cannot have different
rights on one share through configuration alone.

`WriteGuard` in `server.py` enforces it instead. Two details in it were each wrong
once and both failed silently rather than loudly:

- The user is `wsgidav.auth.user_name`. It is not `wsgidav.username`, which does not
  exist, reads as empty, matches no rule, and allows every write.
- The share is `wsgidav.auth.realm`. It is not `PATH_INFO`, because the share prefix
  is stripped before the middleware runs, so a PUT to `/results/hack.txt` arrives
  with `PATH_INFO` of `/hack.txt` and a prefix test never matches.

Both are covered by the test suite. Run it after any change to that file.

## Tests

```bash
./test_exchange.sh                                    # local, starts its own server
BASE=https://<service>.onrender.com \
  ADMIN_PW=... BM101_PW=... ./test_exchange.sh        # against the live service
```

Seventeen checks: anonymous refused, wrong password refused, both accounts on
`/censusfiles`, bm101 read on `/results`, all five write verbs refused for bm101 on
`/results`, admin write and delete allowed, PROPFIND answering 207 so WebDAV clients
work, and path traversal refused.

## The disk matters

`render.yaml` attaches a 10 GB disk at `/var/data`. Without it the folders live in
the container filesystem and every deploy wipes them. `server.py` prints a warning
at start-up when `/var/data` is not a mount point.

## Using it

Browser: open the service URL and sign in. Directory listing with upload.

macOS Finder: Go, Connect to Server, `https://<service>.onrender.com/censusfiles`.

Windows: Map network drive to the same URL.

curl:

```bash
curl -u bm101:<password> -T census_2026.csv https://<service>.onrender.com/censusfiles/census_2026.csv
curl -u bm101:<password> -O https://<service>.onrender.com/results/output_2026.csv
```

rclone, if the other side wants a sync rather than a copy:

```bash
rclone config create c3 webdav url=https://<service>.onrender.com vendor=other user=bm101 pass=<password>
rclone copy ./outgoing c3:censusfiles
```

## Deploy

Blueprint is `render.yaml`. `ADMIN_PASSWORD` and `BM101_PASSWORD` are `sync: false`
and are never committed; Render prompts on first deploy and stores them as service
environment variables.
