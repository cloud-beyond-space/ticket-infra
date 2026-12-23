output "argocd" {
  value = {
    namespace     = helm_release.argocd.namespace
    chart_version = helm_release.argocd.version
    app_version   = helm_release.argocd.metadata.app_version
  }
}
