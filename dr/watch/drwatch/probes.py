"""PC에서 직접 하는 확인: 공개 DNS 조회와 서비스 주소 호출."""
import http.client
import json
import socket
import ssl
import time
import urllib.parse
import urllib.request


def resolve(host, doh_url, timeout=4):
    """공개 DNS(DoH)로 A 레코드를 본다. PC의 DNS 캐시를 피하려는 것이다."""
    url = f"{doh_url}?{urllib.parse.urlencode({'name': host, 'type': 'A'})}"
    req = urllib.request.Request(url, headers={"accept": "application/dns-json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = json.load(r)
    return [a["data"] for a in body.get("Answer", []) if a.get("type") == 1]


def fetch(host, ip, path, timeout=5):
    """DNS가 준 IP로 붙되 이름(SNI, Host)은 서비스 주소로 보낸다."""
    ctx = ssl.create_default_context()
    start = time.monotonic()
    raw = socket.create_connection((ip, 443), timeout=timeout)
    try:
        try:
            sock = ctx.wrap_socket(raw, server_hostname=host)
            verified = True
        except ssl.SSLCertVerificationError:
            raw.close()
            raw = socket.create_connection((ip, 443), timeout=timeout)
            loose = ssl.create_default_context()
            loose.check_hostname = False
            loose.verify_mode = ssl.CERT_NONE
            sock = loose.wrap_socket(raw, server_hostname=host)
            verified = False
        sock.settimeout(timeout)
        request = f"GET {path} HTTP/1.1\r\nHost: {host}\r\nUser-Agent: dr-watch\r\nConnection: close\r\n\r\n"
        sock.sendall(request.encode())
        resp = http.client.HTTPResponse(sock)
        resp.begin()
        resp.read(2048)
        ms = int((time.monotonic() - start) * 1000)
        return {"code": resp.status, "headers": dict(resp.getheaders()), "ms": ms, "cert_verified": verified}
    finally:
        try:
            raw.close()
        except OSError:
            pass


def probe_service(cfg):
    """서비스 헬스 원본 값. 실패해도 예외를 던지지 않고 무엇이 실패했는지 담아 돌려준다."""
    host, path = cfg["host"], cfg["path"]
    out = {"ips": [], "code": None, "headers": {}, "ms": None}
    try:
        out["ips"] = resolve(host, cfg.get("doh_url", "https://cloudflare-dns.com/dns-query"))
    except Exception as e:
        out["dns_error"] = f"공개 DNS 조회 실패: {type(e).__name__}"
        try:
            out["ips"] = sorted({i[4][0] for i in socket.getaddrinfo(host, 443, socket.AF_INET)})
            out["dns_error"] += " (PC의 DNS로 대신 조회)"
        except OSError:
            return out
    if not out["ips"]:
        out["dns_error"] = "DNS 응답에 주소가 없다"
        return out
    try:
        out.update(fetch(host, out["ips"][0], path))
    except (OSError, http.client.HTTPException) as e:
        out["http_error"] = "시간 초과" if isinstance(e, TimeoutError) else f"연결 실패: {type(e).__name__}"
    return out


def cert_days(host, timeout=8):
    """서비스 도메인 인증서가 끝나기까지 남은 날. 이미 끝났으면 0 이하."""
    ctx = ssl.create_default_context()
    ctx.check_hostname = False  # 만료된 인증서도 날짜는 읽어야 한다
    ctx.verify_mode = ssl.CERT_NONE
    with socket.create_connection((host, 443), timeout=timeout) as raw:
        with ctx.wrap_socket(raw, server_hostname=host) as sock:
            der = sock.getpeercert(binary_form=True)
    return cert_days_from_der(der, time.time())


def cert_days_from_der(der, now):
    import tempfile
    pem = ssl.DER_cert_to_PEM_cert(der)
    # 검증을 끈 연결은 getpeercert()가 빈 값을 준다. 표준 라이브러리의 해석기로 날짜만 읽는다
    with tempfile.NamedTemporaryFile("w", suffix=".pem", delete=False) as f:
        f.write(pem)
        path = f.name
    try:
        info = ssl._ssl._test_decode_cert(path)
    finally:
        import os
        os.remove(path)
    return int((ssl.cert_time_to_seconds(info["notAfter"]) - now) // 86400)
