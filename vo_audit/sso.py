"""Autenticacion SSO opcional pre-prueba y renovacion automatica en background para iOS."""

import json
import threading
import time
import urllib.request


def _post(url, body, headers=None, retries=2):
    import re, subprocess
    from urllib.parse import urlparse
    from .doctor import friendly_net_error

    host = urlparse(url).hostname or ""
    cmd = ["curl", "-s", "-S", "--max-time", "20", "-X", "POST", url, "-H", "content-type: application/json"]
    for k, v in (headers or {}).items():
        cmd.extend(["-H", f"{k}: {v}"])
    cmd.extend(["-d", json.dumps(body)])
    try:
        out = subprocess.check_output(cmd, stderr=subprocess.STDOUT)
        if out.strip():
            return out
    except subprocess.CalledProcessError:
        ips = []
        try:
            dig = subprocess.check_output(["dig", "@10.4.10.208", "+short", host], text=True, timeout=5)
            ips = [ln.strip() for ln in dig.splitlines() if re.match(r"^\d+\.\d+\.\d+\.\d+$", ln.strip())]
        except Exception:
            pass
        if not ips:
            known_ips = {
                "st-api-auth-ar.pre.ae1.ar.hrz.corp": ["107.192.194.247", "107.192.195.98"],
                "st-authentication-service-ar.pre.ae1.ar.hrz.corp": ["107.144.217.160"],
            }
            ips = known_ips.get(host, [])
        if ips:
            cmd_res = cmd[:5] + ["--resolve", f"{host}:443:{ips[0]}"] + cmd[5:]
            return subprocess.check_output(cmd_res)

    h = {"content-type": "application/json"}
    h.update(headers or {})
    req = urllib.request.Request(
        url, data=json.dumps(body).encode(), headers=h, method="POST"
    )
    last = None
    for attempt in range(retries + 1):
        try:
            return urllib.request.urlopen(req, timeout=20).read()
        except Exception as e:
            last = e
            if attempt < retries:
                time.sleep(3 * (attempt + 1))
    raise RuntimeError(friendly_net_error(last, url))


def refresh_session(cfg, quiet=False):
    """Ejecuta los 2 POSTs de autenticacion (login + SSO) para refrescar la sesion en backend."""
    from .doctor import friendly_net_error

    try:
        access = json.loads(_post(cfg["login_url"], cfg["login_body"]))["accessToken"]
    except Exception as e:
        raise RuntimeError(
            "login SSO falló: %s" % friendly_net_error(e, cfg["login_url"])
        )
    try:
        _post(cfg["sso_url"], cfg["sso_body"], {"accesstoken": access})
    except Exception as e:
        raise RuntimeError(
            "registro SSO falló: %s" % friendly_net_error(e, cfg["sso_url"])
        )
    if not quiet:
        u = cfg["sso_body"].get("username", "?")
        c = cfg["sso_body"].get("coreUserId", "?")
        print("      sesión SSO refrescada (username=%s, coreUserId=%s)" % (u, c))


def start_keep_alive(cfg, interval_sec):
    """Hilo daemon que renueva la sesion SSO cada interval_sec segundos."""
    stop_evt = threading.Event()

    def _worker():
        while not stop_evt.wait(interval_sec):
            try:
                refresh_session(cfg, quiet=True)
                print("      [keep-alive] sesión SSO renovada en background")
            except Exception as e:
                print("      [keep-alive] aviso: falló refresh (%s)" % e)

    t = threading.Thread(target=_worker, daemon=True)
    t.start()
    return stop_evt


def login_flow(ios_client, cfg):
    """Registra la sesion SSO en backend y relanza la aplicacion iOS."""
    app_pkg = cfg.get("app_pkg") or ""
    refresh_session(cfg, quiet=True)
    print("      sesión SSO registrada en backend; relanzando app iOS...")
    if app_pkg:
        ios_client.ensure_app_foreground(app_pkg, relaunch=True)
        time.sleep(2.5)
