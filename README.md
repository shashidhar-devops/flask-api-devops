# Flask API on AWS EKS

[![CI](https://github.com/shashidhar-devops/flask-api-devops/actions/workflows/ci.yaml/badge.svg)](https://github.com/shashidhar-devops/flask-api-devops/actions/workflows/ci.yaml)

This is my DevOps project. The app is a small Flask API that stores users in a PostgreSQL database. The app is small on purpose, because the work here is everything around it: building the AWS infrastructure with Terraform, deploying with ArgoCD, handling secrets, monitoring, and seeing what happens when things break.

I don't keep the cluster running all the time because it costs money. I build it when I need it and destroy it when I'm done. Two `terraform apply` runs create the infrastructure and install ArgoCD, and ArgoCD installs the rest from this repo. There are no passwords in Git, they are all in AWS Secrets Manager.

Once it was running, I broke it on purpose: I failed over the database, blocked the network, put load on it, and made every alert I wrote fire. The results are in [What I tested](#what-i-tested).

![Architecture](docs/architecture.png)

## Tools

| Area | Used here |
|---|---|
| App | Python 3.11, Flask, gunicorn |
| Database | Amazon RDS for PostgreSQL 15, Multi-AZ |
| CI (Continuous Integration) | GitHub Actions, pytest, Trivy, Docker Hub |
| Infrastructure | Terraform, state in S3 |
| Cluster | Amazon EKS 1.35, nodes in private subnets |
| Delivery | ArgoCD, app-of-apps pattern |
| Secrets | AWS Secrets Manager, External Secrets Operator, KMS |
| Traffic | AWS Load Balancer Controller, Application Load Balancer |
| Scaling | Horizontal Pod Autoscaler, Cluster Autoscaler |
| Metrics and alerts | Prometheus, Grafana, Alertmanager, Slack |
| Logs | Grafana Alloy, Loki, S3 |

## How it works

### When a user sends a request

The request comes in through the internet gateway and goes to the Application Load Balancer, which sits in the public subnets. The load balancer sends it directly to one of the Flask pods on port 5000. The pods run on worker nodes in the private subnets. Flask then queries the RDS database, which is also in the private subnets, and sends the answer back. The connection to the database uses TLS, and Flask checks the database's certificate.

RDS keeps a standby copy of the database in another availability zone. If the main one fails, AWS switches to the standby.

### When I push code

If I push a change to the app, GitHub Actions runs the tests, builds the image and scans it with Trivy. If Trivy finds a high or critical vulnerability that already has a fix, the pipeline stops there. If not, the image goes to Docker Hub with the commit SHA as its tag.

The pipeline then writes that new tag into `k8s/flask-app-deployment.yaml` and commits it. ArgoCD watches Git, not Docker Hub, so this commit is what tells it to deploy the new version. To go back to the old version, I use `git revert`.

### How a password reaches a pod

The real values are in AWS Secrets Manager. RDS creates the database password there by itself and changes it every 7 days. External Secrets Operator reads the values using its own IAM role and creates normal Kubernetes Secrets from them, and the pods use those. EKS encrypts the Secrets with a KMS key before storing them.

### How I find out something is wrong

Prometheus collects metrics from Flask. It can't read metrics from PostgreSQL directly, so postgres-exporter queries the database and Prometheus reads the exporter. If one of my alert rules stays true for long enough, Prometheus tells Alertmanager, and Alertmanager sends a message to Slack. It sends another one when the problem is over.

For logs, Alloy collects them from every pod and pushes them to Loki, which stores them in S3. I look at both metrics and logs in Grafana.

These are the alerts I wrote:

| Alert | Fires when |
|---|---|
| `FlaskNoReadyPods` | No Flask pod has been ready for 2 minutes |
| `FlaskHigh5xxRate` | More than 5% of requests fail for 5 minutes |
| `FlaskHighLatencyP95` | The slowest 5% of successful requests take over 1 second, for 5 minutes |
| `DatabaseDown` | The exporter can't connect to the database for 1 minute |
| `DatabaseMetricsMissing` | There are no database metrics at all for 2 minutes |

## Repository layout

| Folder | What it holds |
|---|---|
| `app/`, `tests/` | The Flask app and its tests |
| `.github/workflows/` | The CI pipeline |
| `terraform/bootstrap` | State bucket and two Secrets Manager entries. Applied once, never destroyed |
| `terraform/infra` | VPC, EKS, nodes, IAM roles, RDS |
| `terraform/platform` | ArgoCD, its projects, and the first Applications |
| `argocd/` | Project rules, and one Application file per component |
| `k8s/` | Flask, postgres-exporter, Ingress, autoscaling, quota, network policies |
| `database/` | Helm chart for the database address and the database secret |
| `cluster/` | Storage class, autoscaler network policy, secret store |
| `monitoring/`, `logging/` | Settings for Prometheus, Grafana, Alertmanager, Loki and Alloy |
| `scripts/` | Teardown script |
| `reference/` | Earlier versions of the setup, no longer used |

## Run it locally

You need Docker.

```bash
cp .env.example .env
```

In `.env`, set the user, password and database name, and change `POSTGRES_HOST` to `db`. Then:

```bash
docker compose up --build
```

```bash
curl http://localhost:5000/health
curl -X POST http://localhost:5000/users -H "Content-Type: application/json" -d '{"username":"test","email":"test@example.com"}'
curl http://localhost:5000/users
```

| Method | Path | What it does |
|---|---|---|
| `GET` | `/health` | Health check, doesn't use the database |
| `GET` | `/users` | List users |
| `POST` | `/users` | Create a user |
| `GET` | `/users/<id>` | Get one user |
| `DELETE` | `/users/<id>` | Delete a user |

## Deploy it on AWS

You need Terraform 1.17 or newer, the AWS CLI and `kubectl`. It costs roughly $0.45 an hour while it runs, so don't forget to shut it down.

**Once per AWS account**

1. Replace the AWS account ID in the bucket names and role ARNs with your own.
2. Create a KMS key with the alias `flask-api-eks-secrets`, and an S3 bucket for the Loki logs.
3. Apply `terraform/bootstrap`, then store the Slack webhook and the Grafana login in the two Secrets Manager entries it creates.

**Every time**

```bash
terraform -chdir=terraform/infra init
terraform -chdir=terraform/infra apply

aws eks update-kubeconfig --name flask-api-cluster --region us-east-1

terraform -chdir=terraform/platform init
terraform -chdir=terraform/platform apply
```

Watch ArgoCD install the rest. It is ready when all 13 Applications are `Synced` and `Healthy`:

```bash
kubectl get applications -n argocd
```

Get the address of the app, then open it with `http://`:

```bash
kubectl get ingress -n flask-app
```

**Shut it down**

```bash
./scripts/cluster_teardown.sh
```

Don't run only `terraform destroy`. The load balancer and some of the disks are created by Kubernetes, so Terraform doesn't know they exist. They would block the destroy or keep costing money. The script deletes those first, checks that they are gone, and then destroys everything else.

## What I tested

I ran all of these on the live cluster.

| Test | Result |
|---|---|
| Database failover to the standby | About 15 seconds of impact, 2 failed requests. Flask recovered without a restart |
| Load test, 20 users at once for 5 minutes | About 54 requests per second, p95 latency 0.85 seconds. Flask scaled from 2 to 4 pods and back |
| `502` errors under load | 9 of 16,187 requests failed. After raising gunicorn's keep-alive above the load balancer's timeout: 0 of 16,021 |
| Exporter stuck after a failover | It hung for 16 minutes and caused false alerts. With a better liveness probe, it recovers in under 2 minutes |
| All five alerts | Each one fired and resolved in Slack |
| Manual change in the cluster | ArgoCD put it back to what Git says |
| Full rebuild from nothing | All 13 Applications became healthy with no manual step |

### Screenshots

All 13 Applications in ArgoCD, installed from this repo:

![ArgoCD Applications](docs/screenshots/argocd-applications.png)

The path of a request in ArgoCD: load balancer, Ingress, Service, Flask pods:

![Flask in ArgoCD](docs/screenshots/argocd-flask-network.png)

Flask blocked from the database. Only the error alert fires, and the latency alert stays quiet, so one problem gives one alert:

![Prometheus alerts](docs/screenshots/prometheus-alerts.png)

Alerts arriving in Slack:

<img src="docs/screenshots/slack-alert.png" alt="Slack alerts" width="600">

## Security

- Nodes and database are in private subnets. Only the load balancer and the NAT gateways are public.
- Each cluster tool that calls AWS has its own IAM role.
- Network policies limit what Flask, postgres-exporter, ArgoCD and the Cluster Autoscaler can reach.
- Flask runs as a non-root user, with a read-only filesystem and no Linux capabilities.
- ArgoCD projects limit which repositories, namespaces and object types each Application may use.
- Flask's metrics are on a separate port that the load balancer never exposes.

## Known limits

I know about these and left them as they are, because the cluster only runs for a few hours at a time.

| Limit | What I would do in a company |
|---|---|
| HTTP only | Get a domain and a certificate, and use HTTPS |
| The cluster's API endpoint is open to the internet, protected by AWS login | Allow only known IP ranges, or use a VPN |
| The app connects as the database's main user | Create a separate user with fewer permissions |
| Pods read the database password only when they start, and RDS changes it every 7 days | Add a tool that restarts pods when a Secret changes |
| One environment, and changes go straight to `master` | Use separate environments, pull requests and reviews |
| Terraform runs from a laptop with a broad IAM user | Run it from a pipeline with its own limited IAM role |
| The database has no deletion protection or final snapshot | Turn both on |
