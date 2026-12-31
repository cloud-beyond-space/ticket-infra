# azurerm_client_config 는 id(구독 · 테넌트 · 클라이언트 · 개체 ID를 base64로 묶은 값)가 공개 Actions 로그에 가려지지 않고 찍혀서 쓰지 않는다
data "azurerm_subscription" "current" {}
