"""어느 폴더에서 불러도 돌게 하는 실행 파일: python run.py  또는  python run.py setup-kube"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from drwatch.__main__ import main  # noqa: E402

main()
