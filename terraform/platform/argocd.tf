resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.9.6"
  namespace        = "argocd"
  create_namespace = true

  values = [yamlencode({
    configs = {
      cm = {
        "resource.customizations.health.argoproj.io_Application" = <<-EOT
          hs = {}
          hs.status = "Progressing"
          hs.message = ""
          if obj.status ~= nil then
            if obj.status.health ~= nil then
              hs.status = obj.status.health.status
              if obj.status.health.message ~= nil then
                hs.message = obj.status.health.message
              end
            end
          end
          return hs
        EOT
      }
    }

    extraObjects = [
      yamldecode(file("${path.module}/../../argocd/network-policy-argocd.yaml"))
    ]
  })]
}

resource "helm_release" "argocd_apps" {
  name       = "argocd-apps"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = "2.0.10"
  namespace  = "argocd"

  depends_on = [helm_release.argocd]

  values = [yamlencode({
    projects = {
      "flask-api" = yamldecode(file("${path.module}/../../argocd/appproject-flask-api.yaml")).spec
      "platform"  = yamldecode(file("${path.module}/../../argocd/appproject-platform.yaml")).spec
    }

    applications = {
      "root" = yamldecode(file("${path.module}/../../argocd/root-app.yaml")).spec
    }
  })]
}
