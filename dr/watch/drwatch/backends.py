"""조회 방식을 고른다. 기본은 라이브러리(sdk), 설치가 안 돼 있거나 설정 backend 가 "cli" 면 명령 방식.

두 방식은 함수 이름과 돌려주는 값이 같다. 명령 방식은 재구축 뒤 값을 대조할 때까지 남겨 둔다.
"""
from . import aws, azure


def pick(cfg):
    """돌려주는 값: (aws 모듈, azure 모듈, 방식 이름)."""
    if cfg.get("backend", "sdk") == "cli":
        return aws, azure, "cli"
    try:
        from . import aws_sdk, azure_sdk
    except ImportError as e:
        print(f"라이브러리가 없어 명령 방식으로 돈다({e.name}). 설치: pip install -r requirements.txt")
        return aws, azure, "cli"
    return aws_sdk, azure_sdk, "sdk"
