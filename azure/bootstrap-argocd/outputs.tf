output "argocd" {
  value = {
    namespace = local.argocd.namespace

    server = {
      chart_version = helm_release.argocd.version
      app_version   = helm_release.argocd.metadata.app_version
    }

    apps = {
      chart_version = helm_release.argocd_apps.version
    }
  }
}
