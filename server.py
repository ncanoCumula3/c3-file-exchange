#!/usr/bin/env python3
"""Two folder file exchange for Render, over HTTPS.

Render cannot host SFTP. Its web services accept HTTP and HTTPS only, on one
public port, and non-HTTP ports are reachable inside the private network and
nowhere else. So this is WebDAV over HTTPS, which is the closest thing Render
can run: the same two folders, the same two accounts, mountable as a drive on
macOS and Windows, and scriptable with curl or rclone.

Shares
    /censusfiles   the counterparty uploads here
    /results       we write back here

Accounts, from the environment so nothing is committed
    ADMIN_USER / ADMIN_PASSWORD    read and write on both shares
    BM101_USER / BM101_PASSWORD    read and write on censusfiles, read on results

The service refuses to start without both passwords and refuses a password under
twelve characters, so an open deploy cannot happen by accident.

Files live on the Render persistent disk at DATA_ROOT, default /var/data, so they
survive a deploy. Without a disk attached the folders are created in the container
filesystem and are lost on every restart, which is why start-up warns loudly.
"""
import os
import sys

from wsgidav.wsgidav_app import WsgiDAVApp
from wsgidav.mw.base_mw import BaseMiddleware
from wsgidav.util import get_module_logger
from cheroot import wsgi

WRITE_METHODS = {"PUT", "DELETE", "MKCOL", "MOVE", "COPY", "PROPPATCH", "LOCK", "POST"}


class WriteGuard(BaseMiddleware):
    """Refuse write methods per user and per share.

    This exists because wsgidav's simple domain controller does NOT enforce
    "roles": ["readonly"]. It accepts the key and ignores it. Tested 10 September
    2026: with readonly declared on bm101 for /results, a PUT returned 201 and a
    DELETE returned 204. The role is documentation, not a control.

    Read-only is a property of a FilesystemProvider, which is per share, so two
    users cannot have different rights on one share through configuration alone.
    Hence this guard. Keep it. Removing it silently reopens write access on
    /results to the counterparty account.
    """

    def __init__(self, wsgidav_app, next_app, config):
        super().__init__(wsgidav_app, next_app, config)
        self.rules = config.get("write_guard", {})
        self.logger = get_module_logger(__name__)

    def is_disabled(self):
        return not self.rules

    def __call__(self, environ, start_response):
        method = environ.get("REQUEST_METHOD", "").upper()
        if method in WRITE_METHODS:
            # Two keys matter and both are easy to get wrong.
            #
            # The user is wsgidav.auth.user_name, NOT wsgidav.username. The latter
            # does not exist, reads as "", matches no rule, and lets every write
            # through with no error anywhere.
            #
            # The share is wsgidav.auth.realm, NOT PATH_INFO. By the time this
            # middleware runs the share prefix has already been stripped, so a PUT
            # to /results/hack.txt arrives with PATH_INFO == "/hack.txt" and a
            # prefix test against "/results" never matches. Verified 10 September
            # 2026 by instrumenting the request.
            user = environ.get("wsgidav.auth.user_name") or ""
            realm = environ.get("wsgidav.auth.realm") or ""
            for share in self.rules.get(user, ()):
                if realm.rstrip("/") == share.rstrip("/"):
                    self.logger.info("write refused: %s %s%s by %s", method, realm,
                                     environ.get("PATH_INFO", ""), user)
                    body = b"Read only for this account on this folder.\n"
                    start_response("403 Forbidden", [
                        ("Content-Type", "text/plain"),
                        ("Content-Length", str(len(body))),
                    ])
                    return [body]
        return self.next_app(environ, start_response)

DATA_ROOT = os.environ.get("DATA_ROOT", "/var/data")
PORT = int(os.environ.get("PORT", "10000"))
SHARES = ("censusfiles", "results")


def _require(name, minlen=0):
    v = os.environ.get(name, "")
    if not v:
        sys.exit(f"FATAL: {name} is not set. Refusing to start.")
    if minlen and len(v) < minlen:
        sys.exit(f"FATAL: {name} is shorter than {minlen} characters. Refusing to start.")
    return v


ADMIN_USER = os.environ.get("ADMIN_USER", "admin")
ADMIN_PASSWORD = _require("ADMIN_PASSWORD", 12)
BM101_USER = os.environ.get("BM101_USER", "bm101")
BM101_PASSWORD = _require("BM101_PASSWORD", 12)

if ADMIN_PASSWORD == BM101_PASSWORD:
    sys.exit("FATAL: the two accounts share a password. Refusing to start.")

for s in SHARES:
    os.makedirs(os.path.join(DATA_ROOT, s), exist_ok=True)

if not os.path.ismount(DATA_ROOT) and DATA_ROOT == "/var/data":
    # Not fatal, because it is legitimate when running locally, but on Render it
    # means the disk is missing and every uploaded file dies at the next deploy.
    print(f"WARNING: {DATA_ROOT} is not a mount point. If this is Render, the "
          f"persistent disk is not attached and uploads will NOT survive a deploy.",
          flush=True)

config = {
    "host": "0.0.0.0",
    "port": PORT,
    "provider_mapping": {f"/{s}": os.path.join(DATA_ROOT, s) for s in SHARES},
    "http_authenticator": {
        "domain_controller": None,          # the built in simple controller
        "accept_basic": True,
        "accept_digest": False,
        "default_to_digest": False,
    },
    "simple_dc": {
        "user_mapping": {
            "/censusfiles": {
                ADMIN_USER: {"password": ADMIN_PASSWORD},
                BM101_USER: {"password": BM101_PASSWORD},
            },
            "/results": {
                ADMIN_USER: {"password": ADMIN_PASSWORD},
                # bm101 collects results and must not overwrite them. Enforced by
                # WriteGuard below, NOT by a role: the role key is ignored by wsgidav.
                BM101_USER: {"password": BM101_PASSWORD},
            },
        }
    },
    "verbose": 1,
    "logging": {"enable_loggers": []},
    "dir_browser": {
        "enable": True,
        "davmount": True,
        "response_trailer": "Cumula 3 file exchange",
    },
    # No anonymous access anywhere, including the root listing.
    # bm101 may read /results and may not change it. WriteGuard sits AFTER the
    # authenticator so the username is resolved by the time it runs.
    "write_guard": {BM101_USER: ["/results"]},
    "middleware_stack": [
        "wsgidav.mw.cors.Cors",
        "wsgidav.error_printer.ErrorPrinter",
        "wsgidav.http_authenticator.HTTPAuthenticator",
        WriteGuard,
        "wsgidav.dir_browser.WsgiDavDirBrowser",
        "wsgidav.request_resolver.RequestResolver",
    ],
}

app = WsgiDAVApp(config)

if __name__ == "__main__":
    print(f"file exchange on :{PORT}  root={DATA_ROOT}  shares={'/'.join(SHARES)}",
          flush=True)
    server = wsgi.Server(bind_addr=("0.0.0.0", PORT), wsgi_app=app,
                         server_name="cumula3-file-exchange",
                         numthreads=10, request_queue_size=50)
    try:
        server.start()
    except KeyboardInterrupt:
        server.stop()
