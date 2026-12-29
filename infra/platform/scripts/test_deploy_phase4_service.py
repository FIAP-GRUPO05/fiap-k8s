import importlib.util
import json
import pathlib
import unittest
from unittest.mock import patch


MODULE_PATH = pathlib.Path(__file__).with_name("deploy_phase4_service.py")
spec = importlib.util.spec_from_file_location("deploy_phase4_service", MODULE_PATH)
deploy_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deploy_module)


class FakeSecrets:
    def get_secret_value(self, SecretId):
        if SecretId != "fiap/develop/postgres-ms-os":
            raise AssertionError(SecretId)
        return {"SecretString": json.dumps({
            "host": "db.internal", "dbname": "oficina_develop_ms_os",
            "username": "ms_os", "password": "test-password",
        })}


class DeployTest(unittest.TestCase):
    def test_only_exact_service_digest_is_accepted(self):
        valid = "456687462806.dkr.ecr.sa-east-1.amazonaws.com/ms-os@sha256:" + "a" * 64
        deploy_module.validate_target("develop", "ms-os", valid)
        for environment, service, image in [
            ("unknown", "ms-os", valid), ("develop", "ms-billing", valid),
            ("develop", "ms-os", valid.replace("@sha256:", ":latest")),
        ]:
            with self.subTest(environment=environment, service=service, image=image):
                with self.assertRaises(ValueError):
                    deploy_module.validate_target(environment, service, image)

    def test_deploy_uses_own_database_and_readiness(self):
        image = "456687462806.dkr.ecr.sa-east-1.amazonaws.com/ms-os@sha256:" + "a" * 64
        documents = []

        def fake_apply(environment, document):
            self.assertEqual(environment, "develop")
            documents.append(document)

        def fake_kubectl(environment, *args, **kwargs):
            if args[0] == "get":
                return type("Result", (), {"stdout": json.dumps({"items": [{
                    "metadata": {}, "status": {"phase": "Running", "containerStatuses": [{"ready": True}]},
                }]})})()
            self.assertEqual(args[0], "rollout")

        with patch.object(deploy_module, "apply", fake_apply), patch.object(
            deploy_module, "kubectl", fake_kubectl
        ):
            deploy_module.deploy("develop", "ms-os", image, FakeSecrets())

        secret = next(doc for doc in documents if doc["kind"] == "Secret")
        deployment = next(doc for doc in documents if doc["kind"] == "Deployment")
        service = next(doc for doc in documents if doc["kind"] == "Service")
        self.assertEqual(secret["metadata"]["name"], "ms-os-db")
        self.assertEqual(service["spec"]["ports"][0]["port"], 8085)
        container = deployment["spec"]["template"]["spec"]["containers"][0]
        self.assertEqual(container["image"], image)
        self.assertEqual(container["readinessProbe"]["httpGet"]["path"],
                         "/actuator/health/readiness")


if __name__ == "__main__":
    unittest.main()
