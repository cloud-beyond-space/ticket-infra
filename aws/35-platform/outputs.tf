output "lbc" {
  value = {
    chart_version = helm_release.lbc.version
    app_version   = helm_release.lbc.metadata.app_version
  }
}
