# Colony Helm Chart

Production-ready Helm chart for deploying microservices on Kubernetes with standardized patterns for OAuth2, OpenTelemetry, and Gateway API.

**Version:** 1.6.4

## Quick Start

```bash

# 0. Test using command and progress once satisfied by the result
 helm install testsvc charts/colony/ -f charts/colony/examples/values-production.yaml --dry-run --debug



# 1. Create OAuth2 secret (if using OAuth2)
kubectl create secret generic myservice-oauth2-cli \
  --from-literal=client-secret='your-secret' -n core

# 2. Install (release name = service name)
helm install myservice ./colony \
  --set image.repository=ghcr.io/antinvestor/myservice \
  --set image.tag=v1.0.0 \
  --set gateway.hostnames[0]=myservice.antinvestor.com \
  --set gateway.hostnames[1]=myservice.antinvestor.org \
  -n core
```

## Features

- ✅ **Kubernetes Orchestration** - Deployment, Service, HPA, PDB, ServiceAccount
- ✅ **Gateway API** - HTTPRoute & GRPCRoute with CORS support
- ✅ **Security** - Non-root containers, dropped capabilities, SecurityContext
- ✅ **Observability** - OpenTelemetry with auto-injected Kubernetes metadata
- ✅ **OAuth2** - Hydra integration with JWT audience verification
- ✅ **GitOps** - FluxCD image automation
- ✅ **Migrations** - Pre-install/upgrade Helm hooks
- ✅ **Network Policies** - Optional traffic isolation
- ✅ **Values Schema** - Validation for required fields

## Prerequisites

- Kubernetes 1.25+
- Gateway API CRDs
- Helm 3.4+ (for schema validation)

## Installation

### 1. Minimal Configuration

```yaml
# values.yaml
image:
  repository: ghcr.io/antinvestor/myservice
  tag: v1.0.0

gateway:
  enabled: true
  hostnames:  # Required
    - myservice.antinvestor.com
    - myservice.antinvestor.org

oauth2:
  enabled: true
  audienceBaseURL: https://api.example.org
  resourcePath: /myservice
  requestedAudiencePaths: []
  clientAssertionAudience: https://oauth2.example.org/oauth2/token
  clientSecretRef:
    name: ""  # Defaults to {release-name}-oauth2-cli
    key: client-secret
```

```bash
helm install myservice ./colony -f values.yaml -n core
```

### 2. Production Configuration

```yaml
# Production settings
replicaCount: 3

serviceAccount:
  create: true
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789:role/myservice

autoscaling:
  enabled: true
  minReplicas: 3
  maxReplicas: 20
  targetCPUUtilizationPercentage: 70

podDisruptionBudget:
  enabled: true
  minAvailable: 50%

networkPolicy:
  enabled: true
  ingressNamespace: envoy-gateway-system
  datastoreNamespace: datastore
  telemetryNamespace: telemetry

resources:
  limits:
    cpu: 1000m
    memory: 1Gi
  requests:
    cpu: 200m
    memory: 400Mi

# Environment variables from ConfigMaps/Secrets
envFrom:
  - configMapRef:
      name: app-config
  - secretRef:
      name: database-creds

# Additional environment variables
env:
  - name: DATABASE_URL
    value: "postgres://$(DB_USER):$(DB_PASS)@pooler-rw.datastore:5432/mydb"
  - name: LOG_LEVEL
    value: "info"
```

See `examples/values-production.yaml` for a complete example.

## Configuration Reference

### Image (Required)

```yaml
image:
  repository: ghcr.io/antinvestor/myservice  # Required
  tag: v1.0.0  # Required
  pullPolicy: IfNotPresent
  pullSecrets:
    - name: ghcr-auth
```

### ServiceAccount

```yaml
serviceAccount:
  create: true  # Default: true
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::ACCOUNT:role/ROLE
  name: ""  # Defaults to release name
```

### Gateway API

```yaml
gateway:
  enabled: true
  type: http  # or grpc
  hostnames:  # Required
    - myservice.antinvestor.com
  httpRoute:
    # Optional: override HTTPRoute hostnames (defaults to gateway.hostnames)
    hostnames: []
    # Optional: custom HTTPRoute rules (replaces default "/" rule)
    rules: []
    # Optional: full HTTPRoute spec override (replaces parentRefs/hostnames/rules)
    spec: {}
  parentRef:
    kind: Gateway
    name: default
    namespace: envoy-gateway-system
    sectionName: https
  cors:  # HTTP only
    enabled: true
    allowOrigins:
      - "https://*"
    allowMethods:
      - GET
      - POST
      - PUT
      - DELETE
    allowCredentials: true
```

### OAuth2

```yaml
oauth2:
  enabled: true
  serviceUri: https://oauth2.antinvestor.com
  adminUri: http://service-authentication-oauth2-hydra-admin.core:4445
  clientSecretRef:
    name: ""  # Defaults to {release-name}-oauth2-cli
    key: client-secret
  audienceBaseURL: "https://api.stawi.org"
  resourcePath: "/myservice"  # → https://api.stawi.org/myservice
  requestedAudiencePaths: ["/notification", "/profile"]
  clientAssertionAudience: "https://oauth2.stawi.org/oauth2/token"
```

### Authorization mode

Authorization is fail-closed by default:

```yaml
authorization:
  mode: enforced
```

Use `disabled` only in explicit local-development or test values.

### Migrating to Colony 2

Colony 2 is a hard switch. Remove `oauth2.audience`, `oauth2.jwtVerifyAudience`, and `oauth2.privateJWT.audience`; the values schema rejects them.

Configure the replacement fields explicitly whenever OAuth is enabled:

- `oauth2.audienceBaseURL`: environment-specific canonical HTTPS API base
- `oauth2.resourcePath`: stable path for the deployed resource service
- `oauth2.requestedAudiencePaths`: stable downstream resource paths
- `oauth2.clientAssertionAudience`: exact OAuth token endpoint URL
- `authorization.mode`: `enforced` unless a local or test deployment intentionally disables authorization

For client-secret authentication, Colony reads `oauth2.clientSecretRef` and defaults its name to `{release-name}-oauth2-cli`. For `private_key_jwt`, set both `oauth2.tokenEndpointAuthMethod: private_key_jwt` and `oauth2.privateJWT.enabled: true`; Colony does not mount a client secret in that mode.

**Secret Creation:**
```bash
kubectl create secret generic myservice-oauth2-cli \
  --from-literal=client-secret='secret-here' -n core
```

### OpenTelemetry

```yaml
opentelemetry:
  enabled: true
  environment: production
  protocol: grpc
  endpoint: http://opentelemetry-collector.telemetry:4317
  insecure: true
  compression: gzip
  exporters:
    traces: otlp
    metrics: otlp
    logs: otlp
```

Automatically injects Kubernetes metadata (pod name, namespace, IP, node) into OTEL resource attributes.

### External DNS

```yaml
externalDNS:
  enabled: true
  # Uses gateway.hostnames automatically
  recordTTL: 180
  recordType: CNAME
  targets:
    - "prod.antinvestor.com"
  cloudflareProxied: true
```

### Migration Job

Defaults (see `values.yaml`):

```yaml
migration:
  enabled: false
  args: ["setup", "migrate"]   # Frame setup steps: schema migration only
  doSetup: false               # true injects DO_SETUP=true
  env: []
  hook:
    enabled: true              # Helm pre-install/pre-upgrade hook
    timeoutSeconds: 300        # the release timeout the hook runs under
    weight: "0"                # must stay above -10
    deletePolicy: before-hook-creation
  ttlSecondsAfterFinished: 300
  backoffLimit: 3
  activeDeadlineSeconds: 240   # whole Job, all retries; must be < hook.timeoutSeconds
```

**Ordering.** With `hook.enabled: true` (default) the Job is a Helm `pre-install,pre-upgrade` hook (`helm.sh/hook`).
Helm, and Flux helm-controller (which runs the Helm SDK), waits for it to complete before it applies the
Deployment, so new pods never serve against an unmigrated schema. A failed migration fails the install/upgrade and
leaves the running Deployment untouched. With `hook.enabled: false` the Job is an ordinary release resource named
`<release>-migration-<revision>`, applied together with the Deployment (the pre-2.0.4 behaviour).

**Migrate vs setup.** `args` selects Frame setup steps. Only the schema migration is safe in a pre-install hook: it
needs nothing but the database. Other steps call services: permission registration needs tenancy and an OAuth token
(for `private_key_jwt`, the signer), bootstrap may call other APIs. As a pre-install hook those deadlock when the
release *is* that service (tenancy registering with itself; authentication signing with its own signer) and fail
whenever a dependency is not up yet. So:

| args | runs | as a hook |
|------|------|-----------|
| `["setup", "migrate"]` (default) | migrate only | safe |
| `["setup", "migrate", "bootstrap"]` | listed steps in order | only if those steps' dependencies already run |
| `["setup"]` or `doSetup: true` | every registered step | only for services whose dependencies are other, running releases |
| `["migrate"]` (legacy) | every registered well-known step (migrate, bootstrap, permissions, verify) — **not** migrate-only | as `["setup"]` |

Run the other steps in a separate Job (e.g. a Flux Kustomization that depends on the release) or set
`hook.enabled: false` for that release. `doSetup: true` forces setup mode; with argv not starting with `setup` every
registered step runs.

**Timeout.** The hook runs within the release timeout (`helm --timeout`, HelmRelease `spec.timeout`, both default
5m) and is killed when it expires. Set `hook.timeoutSeconds` to that timeout; the chart refuses to render when
`activeDeadlineSeconds >= hook.timeoutSeconds`. Example for `spec.timeout: 20m`: `hook.timeoutSeconds: 1200`,
`activeDeadlineSeconds: 900`.

**Name and cleanup.** The hook Job is `<release>-migration` (stable). `before-hook-creation` keeps the latest run,
succeeded or failed, until the next install/upgrade replaces it. Helm does not delete hook resources on uninstall:
after `helm uninstall` remove it with `kubectl delete job <release>-migration` (or rely on
`ttlSecondsAfterFinished`).

**Prerequisites and the ServiceAccount.** Hooks run before any release resource exists, so everything the Job
references (Secrets, ConfigMaps in `env`/`envFrom`, volumes) must exist before the release is applied. The only one
the chart creates is the ServiceAccount: on a first install it is rendered as a `pre-install` hook (weight -10,
before the Job) with Helm's ownership metadata, and the first upgrade adopts it as an ordinary release resource. If
a ServiceAccount with that name already exists and is not owned by this release, the install is refused (the hook
would delete and re-create it); set `serviceAccount.create: false` and `serviceAccount.name` to use it. A release
uninstalled before its first upgrade leaves that ServiceAccount behind; delete it by hand.

**Flux.** Do not set `spec.install.disableHooks` / `spec.upgrade.disableHooks`. Post-renderer patches that target
the Job need hooks to be post-rendered: the helm-controller default (`spec.postRenderStrategy: combined`, Helm 4);
set it explicitly if the `UseHelm3Defaults` feature gate is enabled. Hooks are not in the release manifest, so drift
detection does not touch the Job and a TTL-deleted Job is not re-created.

**Rollback.** Rolling back runs no migration (no `pre-rollback` hook): keep schema changes backward compatible.
Rolling back to a revision rendered by chart 2.0.3 or older re-creates that revision's plain
`<release>-migration-<revision>` Job, which then runs the old image's setup alongside the old Deployment.

### Environment Variables

**Bulk injection from ConfigMaps/Secrets:**
```yaml
envFrom:
  - configMapRef:
      name: app-config
  - secretRef:
      name: app-secrets
```

**Individual variables:**
```yaml
env:
  - name: DATABASE_URL
    value: "postgres://user:pass@host:5432/db"
  - name: SECRET_KEY
    valueFrom:
      secretKeyRef:
        name: app-secret
        key: secret-key
```

## Automatically Set Environment Variables

Colony automatically sets these environment variables:

| Variable | Source | Description |
|----------|--------|-------------|
| `LOG_LEVEL` | `logging.level` | Log level (debug/info/warn/error) |
| `HTTP_PORT` | `service.http.targetPort` | HTTP port |
| `GRPC_PORT` | `service.grpc.targetPort` | gRPC port |
| `OAUTH2_SERVICE_URI` | `oauth2.serviceUri` | OAuth2 service URL |
| `OAUTH2_SERVICE_ADMIN_URI` | `oauth2.adminUri` | OAuth2 admin URL |
| `OAUTH2_SERVICE_CLIENT_ID` | Release name | OAuth2 client ID |
| `OAUTH2_SERVICE_CLIENT_SECRET` | Secret | OAuth2 client secret |
| `OAUTH2_REQUESTED_AUDIENCES` | `oauth2.audienceBaseURL` + `oauth2.requestedAudiencePaths` | Downstream resource audiences |
| `OAUTH2_RESOURCE_AUDIENCE` | `oauth2.audienceBaseURL` + `oauth2.resourcePath` | This resource server's canonical audience |
| `OAUTH2_AUDIENCE_BASE_URL` | `oauth2.audienceBaseURL` | Configurable canonical audience base used by catalog-backed clients |
| `OAUTH2_CLIENT_ASSERTION_AUDIENCE` | `oauth2.clientAssertionAudience` | OAuth token endpoint used by `private_key_jwt` |
| `OTEL_SERVICE_NAME` | Release name | OpenTelemetry service name |
| `OTEL_RESOURCE_ATTRIBUTES` | Auto-generated | OTEL attributes with K8s metadata |
| `K8S_POD_NAME` | Downward API | Pod name |
| `K8S_POD_NAMESPACE` | Downward API | Namespace |
| `K8S_POD_IP` | Downward API | Pod IP |
| `K8S_NODE_NAME` | Downward API | Node name |

## Generated Resources

| Resource | Condition | Description |
|----------|-----------|-------------|
| Deployment | Always | Main application deployment |
| Service | Always | ClusterIP service |
| ServiceAccount | `serviceAccount.create=true` | Pod identity |
| HPA | `autoscaling.enabled=true` | Horizontal autoscaling |
| PDB | `podDisruptionBudget.enabled=true` | Disruption budget |
| HTTPRoute | `gateway.enabled=true` & `type=http` | Gateway API HTTP route |
| GRPCRoute | `gateway.enabled=true` & `type=grpc` | Gateway API gRPC route |
| DNSEndpoint | `externalDNS.enabled=true` | External DNS record |
| NetworkPolicy | `networkPolicy.enabled=true` | Network isolation |
| FluxCD ImageRepository | `fluxcd.enabled=true` | Image monitoring |
| FluxCD ImagePolicy | `fluxcd.enabled=true` | Image update policy |
| Migration Job | `migration.enabled=true` | `helm.sh/hook` pre-install/pre-upgrade (default); completes before the Deployment rolls |

## Design Philosophy

**What Colony Manages:**
- Kubernetes resources (Deployment, Service, HPA, PDB, etc.)
- Core configuration (logging, ports, OAuth2, OpenTelemetry)
- Gateway routing and external access
- GitOps automation

**What Applications Manage:**
- Database connections (via `env` or `envFrom`)
- Queue/messaging configuration
- Caching setup
- Application-specific logic

This separation provides maximum flexibility while maintaining standardized deployment patterns.

## Examples

### HTTP Service with Database

```yaml
image:
  repository: ghcr.io/antinvestor/api
  tag: v1.0.0

gateway:
  enabled: true
  type: http
  hostnames:
    - api.antinvestor.com
  cors:
    enabled: true
    allowOrigins: ["https://*"]

oauth2:
  enabled: true

envFrom:
  - secretRef:
      name: database-credentials

env:
  - name: DATABASE_URL
    value: "postgres://$(DB_USER):$(DB_PASS)@pooler-rw.datastore:5432/api"
```

### gRPC Service

```yaml
image:
  repository: ghcr.io/antinvestor/profile
  tag: v2.1.0

service:
  grpc:
    enabled: true
    port: 50051
  http:
    enabled: false

gateway:
  enabled: true
  type: grpc
  hostnames:
    - profile.antinvestor.com

oauth2:
  enabled: true
  audienceBaseURL: "https://api.stawi.org"
  resourcePath: "/profile"
  requestedAudiencePaths: ["/notification"]
  clientAssertionAudience: "https://oauth2.stawi.org/oauth2/token"
```

## Troubleshooting

### Check Pod Status
```bash
kubectl get pods -n core -l app.kubernetes.io/name=myservice
kubectl describe pod -n core <pod-name>
kubectl logs -n core <pod-name>
```

### Check Gateway Routes
```bash
kubectl get httproute -n core myservice -o yaml
kubectl get grpcroute -n core myservice -o yaml
```

### Verify OAuth2 Secret
```bash
kubectl get secret myservice-oauth2-cli -n core
```

### Test Service Internally
```bash
kubectl run -it --rm test --image=curlimages/curl --restart=Never -- \
  curl http://myservice.core/healthz
```

### Check Migration Job
```bash
kubectl logs -n core job/myservice-migration
kubectl get job -n core myservice-migration
```

## Key Concepts

### Release Name = Service Name
The Helm release name is used as the service name throughout the chart. This is the Helm-native approach.

```bash
# Release name "myservice" creates:
# - Deployment: myservice
# - Service: myservice.core.svc.cluster.local
# - OAuth2 client ID: myservice
# - OTEL service name: myservice
helm install myservice ./colony -n core
```

### Namespace via CLI
Specify namespace using Helm's `-n` flag instead of in values:

```bash
helm install myservice ./colony -n core
helm install myservice ./colony -n staging
```

### Gateway Hostnames
The `gateway.hostnames` list is used for:
- HTTPRoute/GRPCRoute hostname
- External DNS record (if enabled)

### Values Schema
The chart includes `values.schema.json` for validation. Helm 3.4+ will validate:
- Required fields (`image.repository`) and optional (`image.tag`, defaults to `Chart.appVersion`)
- Data types and value ranges
- Enum values

## Best Practices

1. **Always use HTTPS in production** - Configure TLS in your Gateway
2. **Enable NetworkPolicy** - Restrict traffic to necessary services only
3. **Use ServiceAccount with IAM** - For cloud provider integration (IRSA/Workload Identity)
4. **Set resource limits** - Profile your service and set appropriate limits
5. **Enable PodDisruptionBudget** - Ensure availability during node maintenance
6. **Use envFrom for bulk config** - Simpler than individual env vars
7. **Test migrations thoroughly** - Use `activeDeadlineSeconds` to prevent hangs
8. **Monitor with OpenTelemetry** - Enable for all production services
9. **Use FluxCD for GitOps** - Automate image updates
10. **Keep secrets out of Git** - Use external secret managers or create manually

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for version history and migration guides.

## License

Copyright © Antinvestor Team. Licensed under the [Apache License 2.0](../../LICENSE).

## Support

For issues or questions:
- Check the examples in `examples/values-production.yaml`
- Review the CHANGELOG for migration guides
- Create an issue in the repository
