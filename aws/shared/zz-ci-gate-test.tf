# CI 검사 시험용. 병합하지 않는다
# 포맷 검사(terraform fmt)가 막는지 본다: 정렬이 틀린 코드
locals {
      ci_gate_test="format"
  ci_gate_test_second   =    "format"
}
