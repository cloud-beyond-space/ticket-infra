"""로그인. 지금은 dr-watch 자체 계정(이름, 비밀번호)을 쓴다.

누가 요청했는지 알아내는 곳은 server.py의 _user() 하나다. 나중에 Azure 로그인으로 바꿀 때는
앞단(App Gateway 등)이 넣어 주는 사용자 머리글을 읽도록 그 함수만 바꾸면 된다.
계정이 하나도 없으면 로그인 없이 연다(이 기기 안에서만 열릴 때의 개발용).
비밀번호는 scrypt 해시로만 저장한다. 원래 글자는 어디에도 남기지 않는다.
"""
import hashlib
import hmac
import os
import secrets
import time

MIN_PASSWORD = 8
SESSION_HOURS = 12
COOKIE = "drwatch_session"


def hash_password(password, salt_hex=None):
    salt = bytes.fromhex(salt_hex) if salt_hex else os.urandom(16)
    digest = hashlib.scrypt(password.encode("utf-8"), salt=salt, n=2 ** 14, r=8, p=1, dklen=32)
    return salt.hex(), digest.hex()


def verify(password, salt_hex, hash_hex):
    return hmac.compare_digest(hash_password(password, salt_hex)[1], hash_hex)


class Sessions:
    """로그인한 브라우저 목록. 프로그램을 다시 켜면 모두 다시 로그인한다."""

    def __init__(self, hours=SESSION_HOURS, clock=time.time):
        self.ttl, self.clock, self.items = hours * 3600, clock, {}

    def create(self, name):
        token = secrets.token_urlsafe(32)
        self.items[token] = (name, self.clock() + self.ttl)
        return token

    def user(self, token):
        entry = self.items.get(token or "")
        if not entry:
            return None
        if entry[1] < self.clock():
            self.items.pop(token, None)
            return None
        return entry[0]

    def drop(self, token):
        self.items.pop(token or "", None)


class Throttle:
    """같은 주소에서 연달아 틀리면 잠깐 막는다."""

    def __init__(self, limit=5, wait=30, clock=time.time):
        self.limit, self.wait, self.clock, self.fails = limit, wait, clock, {}

    def blocked(self, who):
        count, until = self.fails.get(who, (0, 0))
        return count >= self.limit and self.clock() < until

    def fail(self, who):
        count, _ = self.fails.get(who, (0, 0))
        self.fails[who] = (count + 1, self.clock() + self.wait)

    def ok(self, who):
        self.fails.pop(who, None)


def cookie_token(header):
    for part in (header or "").split(";"):
        key, _, value = part.strip().partition("=")
        if key == COOKIE:
            return value
    return None


def manage(store, argv):
    """python run.py add-user 이름 / del-user 이름 / users. 비밀번호는 화면에 보이지 않게 직접 친다."""
    import getpass
    cmd = argv[0]
    if cmd == "users":
        names = store.user_names()
        print("\n".join(names) if names else "계정이 없다. 로그인 없이 열린다.")
        return 0
    if len(argv) < 2 or not argv[1].strip():
        print("이름을 적는다. 예: python run.py add-user 팀장")
        return 2
    name = argv[1].strip()[:40]
    if cmd == "del-user":
        print("지웠다." if store.delete_user(name) else "그런 계정이 없다.")
        return 0
    first = getpass.getpass("비밀번호: ")
    if len(first) < MIN_PASSWORD:
        print(f"비밀번호는 {MIN_PASSWORD}자 이상이어야 한다.")
        return 2
    if first != getpass.getpass("한 번 더: "):
        print("두 번 친 것이 다르다.")
        return 2
    store.save_user(name, *hash_password(first))
    print(f"'{name}' 계정을 저장했다. 이제부터 화면을 열면 로그인이 필요하다.")
    return 0
