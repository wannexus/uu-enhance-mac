#!/usr/bin/env python3
"""本地 MITM 代理：只用于拦截 UU远程 的会员 API，其余全部透传。
用法: python3 mitm.py [端口]  （默认 8899）
日志: /tmp/mitm/traffic.log
"""
import base64, json, os, re, socket, ssl, sys, threading, time

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8899
LOG = open(os.environ.get("UUE_MITM_LOG", "/tmp/uu-mitm/traffic.log"), "a", buffering=1)
UPSTREAM_IP = "112.13.123.98"

def log(*a):
    msg = " ".join(str(x) for x in a)
    LOG.write(f"[{time.strftime('%H:%M:%S')}] {msg}\n")

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def ctx_server():
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    c.load_cert_chain(os.path.join(ROOT, "certs/leaf.pem"), os.path.join(ROOT, "certs/leaf.key"))
    c.set_alpn_protocols(["http/1.1"])
    return c

def ctx_client():
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    c.check_hostname = False
    c.verify_mode = ssl.CERT_NONE
    return c

NOW = int(time.time())
FAR = int(os.environ.get("UUE_FAR", "4102444800"))          # 2100-01-01，够任何有效期判断

def grant_limit(lim):
    """把一条 limit 变成「全部放开」"""
    if not isinstance(lim, dict):
        return {"enable": True}
    out = dict(lim)
    if "enable" in out or not out:
        out["enable"] = True
    if "quality" in out:
        # 客户端画质枚举（见 zh-Hans Localizable：auto/speed/normal/highDefinition/blue/original）
        # 服务端下发的免费档是 general，VIP 侧的具体 token 文档没写，这里把两套命名全给，
        # 客户端按自己的 token 取交集命中即可。
        out["quality"] = ["auto", "general", "speed", "normal", "highDefinition",
                          "high", "blue", "bluray", "ultra", "original"]
    if "fps" in out:
        out["fps"] = [30, 60, 90, 120, 144, 165]
    if "max_bitrate" in out:
        out["max_bitrate"] = 100000000
    if "max_total_speed" in out:
        out["max_total_speed"] = 100000000
    if "allow_custom" in out:
        out["allow_custom"] = True
    if "enable" not in out and not any(k in out for k in ("quality", "fps", "max_bitrate",
                                                          "max_total_speed", "allow_custom")):
        out["enable"] = True
    return out

def spoof_user_info(d):
    data = d.get("data")
    if not isinstance(data, dict):
        return []
    changed = []
    if os.environ.get("UUE_TAG"):
        data["nickname"] = os.environ["UUE_TAG"]; changed.append("nickname")
    if data.get("member_type") != 2:
        data["member_type"] = 2; changed.append("member_type")
    if data.get("member_display_status") != 1:
        data["member_display_status"] = 1; changed.append("member_display_status")
    if (data.get("member_expired_at") or 0) < FAR:
        data["member_expired_at"] = FAR; changed.append("member_expired_at")
    if data.get("member_trial_status") not in (None, 0):
        data["member_trial_status"] = 0; changed.append("member_trial_status")
    data["member_additional_desc"] = "全球会员（本地增强）"
    data["pending_member_info_list"] = []
    d["data"] = data
    return changed

def spoof_entitlements(d):
    data = d.get("data")
    if not isinstance(data, dict):
        return []
    changed = []
    data["version"] = int(data.get("version") or 0) + 1
    data["checkpoint_at"] = int(NOW)
    if (data.get("expired_at") or 0) < FAR:
        data["expired_at"] = FAR; changed.append("expired_at")
    feats = data.get("features") or {}
    for name, feat in feats.items():
        periods = feat.get("periods") or [{}]
        base = dict(periods[0]) if periods else {}
        if os.environ.get("UUE_STRICT"):
            base["start_time"] = base.get("start_time")
            base["end_time"] = base.get("end_time")
            base["limit"] = grant_limit(base.get("limit") or {})
            feat["periods"] = [base]
        else:
            # 给两条周期：grant_type=1（正式购买）与 2（赠送/试用），哪种语义被客户端认都成立。
            lim = grant_limit(base.get("limit") or {})
            feat["periods"] = [
                {"start_time": NOW - 86400, "end_time": FAR, "grant_type": 1, "limit": dict(lim)},
                {"start_time": NOW - 86400, "end_time": FAR, "grant_type": 2, "limit": dict(lim)},
            ]
        changed.append(name)
    data["features"] = feats
    d["data"] = data
    return changed

def maybe_rewrite(host, path, body):
    low = (host + path).lower()
    try:
        obj = json.loads(body)
    except Exception:
        return body
    if not isinstance(obj, dict):
        return body
    if os.environ.get("UUE_BREAK") and os.environ["UUE_BREAK"] in path:
        log(f"  打断 {path}")
        return json.dumps({"code": 500, "msg": "broken", "data": None}).encode()
    changed = []
    if "user/info" in low:
        changed = spoof_user_info(obj)
    elif "member/entitlements" in low:
        changed = spoof_entitlements(obj)
    elif any(t in low for t in ("member", "entitle", "permission", "privilege", "vip", "benefit")):
        changed = ["(未识别，原样放行)"]
    if not changed:
        return body
    log(f"  改写 {path}: {len(changed)} 项 {changed[:6]}")
    try:
        d = os.environ.get("UUE_MITM_BODIES", "/tmp/uu-mitm/bodies")
        fn = path.strip("/").replace("/", "_").replace("?", "_")[:70]
        open(os.path.join(d, fn + ".rewritten.json"), "wb").write(
            json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode())
    except Exception:
        pass
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()

def read_http(reader):
    line = reader.readline()
    if not line:
        return None, None, None, None
    headers = {}
    while True:
        l = reader.readline()
        if not l or l in (b"\r\n", b"\n"):
            break
        k, _, v = l.decode("latin1").partition(":")
        headers[k.strip().lower()] = v.strip()
    body = b""
    if headers.get("content-length"):
        body = reader.read(int(headers["content-length"]))
    elif headers.get("transfer-encoding", "").lower() == "chunked":
        chunks = []
        while True:
            sz = int(reader.readline().strip() or b"0", 16)
            if sz == 0:
                reader.readline(); break
            chunks.append(reader.read(sz)); reader.readline()
        body = b"".join(chunks)
    parts = line.decode("latin1").split()
    return (parts[0] if parts else ""), headers, body, line.decode("latin1").strip()

def dump_body(path, body):
    try:
        os.makedirs(os.environ.get("UUE_MITM_BODIES", "/tmp/uu-mitm/bodies"), exist_ok=True)
        fn = path.strip("/").replace("/", "_").replace("?", "_")[:80] or "root"
        open(os.path.join(os.environ.get("UUE_MITM_BODIES", "/tmp/uu-mitm/bodies"), f"{fn}.json"), "wb").write(body)
    except Exception:
        pass

def decode_chunked(data):
    out = b""
    i = 0
    while True:
        j = data.index(b"\r\n", i)
        size = int(data[i:j].split(b";")[0], 16)
        if size == 0:
            break
        out += data[j + 2:j + 2 + size]
        i = j + 4 + size
    return out

def forward_tls(host, port, payload):
    ips = []
    try:
        ips = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)
    except Exception:
        pass
    target = ips[0][4][0] if ips else UPSTREAM_IP
    if target.startswith("127.") or target.startswith("0."):
        target = UPSTREAM_IP
    raw = socket.create_connection((target, port), timeout=15)
    tls = ctx_client().wrap_socket(raw, server_hostname=host)
    return tls

def handle(conn, addr):
    try:
        conn.settimeout(30)
        r = conn.makefile("rb")
        method, headers, body, rawline = read_http(r)
        if not method:
            return
        if method.upper() == "CONNECT":
            hostport = rawline.split()[1]
            host, _, port = hostport.partition(":")
            port = int(port or 443)
            conn.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            sconn = ctx_server().wrap_socket(conn, server_side=True)
            sr = sconn.makefile("rb")
            _, hdrs, rbody, reqline = read_http(sr)
            if not reqline or len(reqline.split()) < 3:
                return
            m, path, ver = reqline.split(" ", 2)
            log(f"TLS {host} {m} {path} (+{len(rbody)}B)")
            up = forward_tls(host, port, b"")
            payload = f"{m} {path} {ver}\r\n".encode()
            hdrs = dict(hdrs); hdrs["connection"] = "close"
            hdrs.pop("proxy-connection", None)
            for k, v in hdrs.items():
                payload += f"{k}: {v}\r\n".encode()
            payload += b"\r\n" + rbody
            up.sendall(payload)
            resp = b""
            while True:
                try:
                    chunk = up.recv(65536)
                except Exception:
                    break
                if not chunk:
                    break
                resp += chunk
            if not resp:
                return
            head, _, rbody2 = resp.partition(b"\r\n\r\n")
            dump_body(path, rbody2)
            htxt = head.decode("latin1")
            if "chunked" in htxt.lower():
                try:
                    rbody2 = decode_chunked(rbody2)
                except Exception:
                    pass
            if "member" in path or "user/info" in path:
                reqh = {k.lower(): v for k, v in hdrs.items()}
                enc = dict((k.lower(), v) for k, v in re.findall(r"([A-Za-z-]+): *([^\r\n]+)", htxt)).get("content-encoding")
                first = htxt.split("\r\n")[0][:60]
                log("  REQHDR " + path + " inm=" + str(reqh.get("if-none-match")) + " ae=" + str(reqh.get("accept-encoding")))
                if os.environ.get("UUE_DUMP_HDRS"):
                    try:
                        hd = os.environ.get("UUE_MITM_HDRS", "/tmp/uu-mitm/hdrs")
                        os.makedirs(hd, exist_ok=True)
                        fn = (host + path).strip("/").replace("/", "_").replace("?", "_")[:80]
                        with open(os.path.join(hd, fn + ".txt"), "w") as hf:
                            for k, v in reqh.items():
                                hf.write(f"{k}: {v}\n")
                    except Exception:
                        pass
                log("  STATUS " + first + " enc=" + str(enc))
                log("  HDRS " + " | ".join(htxt.split("\r\n")[1:])[:900])
            newbody = maybe_rewrite(host, path, rbody2)
            ih = htxt.index("\r\n")
            status_line = htxt[:ih]
            hdrs2 = [l for l in htxt[ih + 2:].split("\r\n")
                     if l and not l.lower().startswith(("content-length", "transfer-encoding", "connection"))]
            out = status_line + "\r\n" + "\r\n".join(hdrs2)
            if hdrs2:
                out += "\r\n"
            out += f"content-length: {len(newbody)}\r\nconnection: close\r\n\r\n"
            sconn.sendall(out.encode("latin1") + newbody)
            log(f"  回包 {len(newbody)}B")
            try: sr.close()
            except Exception: pass
            try: sconn.close()
            except Exception: pass
            up.close()
            return
        # 明文 HTTP
        log(f"HTTP {method} {rawline}")
        conn.sendall(b"HTTP/1.1 502 Bad Gateway\r\ncontent-length: 0\r\n\r\n")
    except Exception as e:
        log("异常", type(e).__name__, e)
    finally:
        try: conn.close()
        except Exception: pass

def main():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", PORT))
    s.listen(50)
    log(f"MITM 代理启动 :{PORT}")
    while True:
        c, a = s.accept()
        threading.Thread(target=handle, args=(c, a), daemon=True).start()

if __name__ == "__main__":
    main()
