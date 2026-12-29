"""Deploy an approved Phase 4 ECR digest into a private EKS namespace."""

import base64
import json
import os
import re
import subprocess


ACCOUNT = "456687462806"
REGION = "sa-east-1"
ENVIRONMENTS = {"develop"}
SERVICES = {"ms-os": {"port": 8085, "database": True}}


def validate_target(environment, service, image):
    if environment not in ENVIRONMENTS or service not in SERVICES:
        raise ValueError("Unknown environment or Phase 4 service")
    prefix = f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{service}"
    if not re.fullmatch(re.escape(prefix) + r"@sha256:[a-f0-9]{64}", image):
        raise ValueError("Deploy requires an immutable ECR digest for this service")


def kubectl(environment, *args, document=None, capture=False):
    return subprocess.run(
        ["kubectl", "-n", environment, *args],
        input=json.dumps(document) if document is not None else None,
        text=True,
        check=True,
        capture_output=capture,
    )


def apply(environment, document):
    kubectl(environment, "apply", "--server-side", "--field-manager=fiap-phase4-cicd",
            "-f", "-", document=document)


def database_environment(secrets, environment, service):
    value = json.loads(secrets.get_secret_value(
        SecretId=f"fiap/{environment}/postgres-{service}")["SecretString"])
    expected = f"oficina_{environment}_{service.replace('-', '_')}"
    if value["dbname"] != expected:
        raise ValueError("Phase 4 database secret points to the wrong database")
    return {
        "DB_URL": f"jdbc:postgresql://{value['host']}:5432/{value['dbname']}?sslmode=require",
        "DB_USER": value["username"],
        "DB_PASSWORD": value["password"],
    }


def deploy(environment, service, image, secrets):
    validate_target(environment, service, image)
    port = SERVICES[service]["port"]
    labels = {"app": service}
    apply(environment, {
        "apiVersion": "v1", "kind": "ServiceAccount",
        "metadata": {"name": service}, "automountServiceAccountToken": False,
    })
    values = database_environment(secrets, environment, service)
    apply(environment, {
        "apiVersion": "v1", "kind": "Secret", "metadata": {"name": f"{service}-db"},
        "type": "Opaque", "data": {
            key: base64.b64encode(value.encode()).decode() for key, value in values.items()
        },
    })
    container = {
        "name": service, "image": image, "imagePullPolicy": "IfNotPresent",
        "ports": [{"name": "http", "containerPort": port}],
        "envFrom": [{"secretRef": {"name": f"{service}-db"}}],
        "env": [
            {"name": "SERVER_PORT", "value": str(port)},
            {"name": "OUTBOX_PUBLISHER_ENABLED", "value": "false"},
            {"name": "MANAGEMENT_ENDPOINT_HEALTH_PROBES_ENABLED", "value": "true"},
            {"name": "SPRING_PROFILES_ACTIVE", "value": "json-logs"},
        ],
        "startupProbe": {"httpGet": {"path": "/actuator/health", "port": "http"},
                         "periodSeconds": 10, "failureThreshold": 36},
        "readinessProbe": {"httpGet": {"path": "/actuator/health/readiness", "port": "http"},
                           "periodSeconds": 10},
        "livenessProbe": {"httpGet": {"path": "/actuator/health/liveness", "port": "http"},
                          "periodSeconds": 10},
        "securityContext": {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
                            "capabilities": {"drop": ["ALL"]}},
        "resources": {"requests": {"cpu": "200m", "memory": "512Mi"},
                      "limits": {"cpu": "1", "memory": "768Mi"}},
        "volumeMounts": [{"name": "java-tmp", "mountPath": "/tmp"}],
    }
    apply(environment, {
        "apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": service},
        "spec": {"replicas": 1, "selector": {"matchLabels": labels},
                 "template": {"metadata": {"labels": {**labels, "environment": environment}},
                              "spec": {"serviceAccountName": service,
                                       "automountServiceAccountToken": False,
                                       "securityContext": {"runAsNonRoot": True, "runAsUser": 10001,
                                                           "runAsGroup": 10001,
                                                           "seccompProfile": {"type": "RuntimeDefault"}},
                                       "containers": [container],
                                       "volumes": [{"name": "java-tmp", "emptyDir": {"sizeLimit": "128Mi"}}]}}},
    })
    apply(environment, {
        "apiVersion": "v1", "kind": "Service", "metadata": {"name": service},
        "spec": {"type": "ClusterIP", "selector": labels,
                 "ports": [{"name": "http", "port": port, "targetPort": "http"}]},
    })
    kubectl(environment, "rollout", "status", f"deployment/{service}", "--timeout=8m")
    pods = json.loads(kubectl(environment, "get", "pods", "-l", f"app={service}",
                              "-o", "json", capture=True).stdout)["items"]
    active = [pod for pod in pods if not pod["metadata"].get("deletionTimestamp")]
    if not active or not all(pod["status"].get("phase") == "Running" and
                             pod["status"].get("containerStatuses") and
                             all(state.get("ready") for state in pod["status"]["containerStatuses"])
                             for pod in active):
        raise RuntimeError("Phase 4 service pods failed their Kubernetes readiness checks")
    print(f"Ready: {service} in {environment}, image {image}")


def main():
    import boto3

    environment = os.environ["DEPLOY_NAMESPACE"]
    service = os.environ["DEPLOY_SERVICE"]
    image = os.environ["IMAGE_URI"]
    validate_target(environment, service, image)
    deploy(environment, service, image, boto3.client("secretsmanager", region_name=REGION))


if __name__ == "__main__":
    main()
