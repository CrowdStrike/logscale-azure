# Gateway API controller and configuration for Azure
#
# Uses Azure Application Gateway for Containers (AGC) as the Gateway API implementation.
# AGC is an AKS managed addon — equivalent to AWS's ALB Controller.
#
# Pattern mirrors logscale-aws/gateway-api.tf:
# - ApplicationLoadBalancer CR (like AWS LoadBalancerConfiguration)
# - BackendTLSPolicy (like AWS TargetGroupConfiguration with protocol=HTTPS)

locals {
  gateway_class_name = "${module.azure-kubernetes.k8s_cluster_name}-gateway-class"
}

# ApplicationLoadBalancer CR — tells the ALB controller to provision AGC resources.
# Referenced by GatewayClass parametersRef (like AWS's LoadBalancerConfiguration).
resource "kubernetes_manifest" "alb" {
  manifest = {
    apiVersion = "alb.networking.azure.io/v1"
    kind       = "ApplicationLoadBalancer"
    metadata = {
      name      = "${local.resource_name_prefix}-alb"
      namespace = var.logscale_cluster_k8s_namespace_name
    }
    spec = {
      associations = [module.azure-core.agc_subnet_id]
    }
  }

  depends_on = [module.azure-kubernetes, helm_release.alb_controller]
}

# BackendTLSPolicy — Azure-native stable CRD for HTTPS to LogScale pods.
# Equivalent to AWS's TargetGroupConfiguration { protocol = "HTTPS" }.
resource "kubernetes_manifest" "backend_tls_policy_ui" {
  manifest = {
    apiVersion = "alb.networking.azure.io/v1"
    kind       = "BackendTLSPolicy"
    metadata = {
      name      = "${local.resource_name_prefix}-ui-backend-tls"
      namespace = var.logscale_cluster_k8s_namespace_name
    }
    spec = {
      targetRef = {
        group     = ""
        kind      = "Service"
        name      = "${module.azure-kubernetes.k8s_cluster_name}-ui-cip-gw"
        namespace = var.logscale_cluster_k8s_namespace_name
      }
      default = {
        sni = "${module.azure-kubernetes.k8s_cluster_name}.${var.logscale_cluster_k8s_namespace_name}"
        ports = [{ port = 8080 }]
        verify = {
          caCertificateRef = {
            name  = "${module.azure-kubernetes.k8s_cluster_name}-ca-keypair"
            group = ""
            kind  = "Secret"
          }
          subjectAltName = "${module.azure-kubernetes.k8s_cluster_name}.${var.logscale_cluster_k8s_namespace_name}"
        }
      }
    }
  }

  depends_on = [module.logscale]
}

# =============================================================================
# Self-signed TLS certificate for the Gateway listener (TM FQDN).
# Allows the Gateway to serve HTTPS immediately without waiting for cert-manager.
# cert-manager will overwrite with a real cert once TM routes to AGC.
# =============================================================================

resource "tls_private_key" "gateway" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "gateway" {
  private_key_pem = tls_private_key.gateway.private_key_pem

  subject {
    common_name = "${var.global_logscale_hostname}.trafficmanager.net"
  }

  validity_period_hours = 8760
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = ["${var.global_logscale_hostname}.trafficmanager.net"]
}

resource "kubernetes_secret_v1" "gateway_tls" {
  metadata {
    name      = "${var.global_logscale_hostname}.trafficmanager.net"
    namespace = var.logscale_cluster_k8s_namespace_name
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_self_signed_cert.gateway.cert_pem
    "tls.key" = tls_private_key.gateway.private_key_pem
  }

  depends_on = [module.pre-install]
}

# Self-signed TLS certificate for the per-cluster AGC FQDN (populated on re-apply).
resource "tls_private_key" "gateway_agc" {
  count     = local.agc_gateway_fqdn != "" ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "gateway_agc" {
  count           = local.agc_gateway_fqdn != "" ? 1 : 0
  private_key_pem = tls_private_key.gateway_agc[0].private_key_pem

  subject {
    common_name = local.agc_gateway_fqdn
  }

  validity_period_hours = 8760
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = [local.agc_gateway_fqdn]
}

resource "kubernetes_secret_v1" "gateway_agc_tls" {
  count = local.agc_gateway_fqdn != "" ? 1 : 0

  metadata {
    name      = local.agc_gateway_fqdn
    namespace = var.logscale_cluster_k8s_namespace_name
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_self_signed_cert.gateway_agc[0].cert_pem
    "tls.key" = tls_private_key.gateway_agc[0].private_key_pem
  }

  depends_on = [module.pre-install]
}

resource "null_resource" "patch_ca_secret" {
  triggers = {
    cluster_id = module.azure-kubernetes.k8s_cluster_id
  }

  provisioner "local-exec" {
    command = <<-EOT
      for i in 1 2 3 4 5 6; do
        CA_CRT=$(kubectl get secret -n ${var.logscale_cluster_k8s_namespace_name} ${module.azure-kubernetes.k8s_cluster_name}-ca-keypair -o jsonpath='{.data.tls\.crt}' 2>/dev/null)
        [ -n "$CA_CRT" ] && break
        echo "Waiting for CA secret (attempt $i)..."
        sleep 30
      done
      [ -z "$CA_CRT" ] && echo "CA secret not found, skipping patch" && exit 0
      kubectl patch secret -n ${var.logscale_cluster_k8s_namespace_name} ${module.azure-kubernetes.k8s_cluster_name}-ca-keypair \
        --type='json' -p="[{\"op\":\"add\",\"path\":\"/data/ca.crt\",\"value\":\"$CA_CRT\"}]"
    EOT

    environment = {
      KUBECONFIG = module.azure-kubernetes.kubeconfig_path
    }
  }

  depends_on = [module.logscale]
}
