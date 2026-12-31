"""실행: python -m drwatch            (화면 띄우기)
       python -m drwatch setup-kube (클러스터 접속 파일 만들기)
       python -m drwatch add-user 이름 / del-user 이름 / users (로그인 계정)"""
import os
import sys

from . import auth, config, kube
from .collector import Collector
from .server import serve
from .store import Store


def main():
    cfg = config.load()
    if len(sys.argv) > 1 and sys.argv[1] == "setup-kube":
        return kube.setup(cfg)
    store = Store(os.environ.get("DRWATCH_DB") or os.path.join(config.ROOT, "drwatch.sqlite3"))
    if len(sys.argv) > 1 and sys.argv[1] in ("add-user", "del-user", "users"):
        return auth.manage(store, sys.argv[1:])
    collector = Collector(cfg, store)
    collector.start()
    try:
        serve(cfg, store, collector)
    except KeyboardInterrupt:
        print("끝.")


if __name__ == "__main__":
    main()
