# 경보 메일을 받을 주소. 저장소에 올리지 않는다(terraform.tfvars 는 .gitignore 대상)
# apply 뒤 각 주소로 온 확인 메일의 링크를 눌러야 구독이 켜진다
variable "alert_emails" {
  type    = list(string)
  default = []
}
