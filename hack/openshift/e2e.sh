#!/usr/bin/env bash
#
# Build func from this checkout and run the e2e suite on an OpenShift cluster
# with no Knative (raw deployer). Run cluster-prepare.sh first. See README.md.
#
# Environment (all optional):
#   FUNC_BIN        prebuilt func binary to run instead of building one here
#   FUNC_UTILS_IMG  func-utils image baked into func and the dialer (default:
#                   pinned in Dockerfile.func.rhel9.ci; Prow passes the PR's)
#   KUBECONFIG      default ~/.kube/config
#   NAMESPACE       default: the current oc project
#   FUNC_E2E_REGISTRY        override for external push (default: Route hostname)
#   FUNC_E2E_CLUSTER_REGISTRY override for in-cluster pull (default: svc:5000)
#
# Arguments go to go test and override the defaults below:
#   ./e2e.sh -run TestCore_Deploy_Basic
#   ./e2e.sh -skip '^$'       # also run the tests skipped by default
#   ./e2e.sh -timeout 30m

set -o errexit -o nounset -o pipefail
cd "$(dirname "$0")/../.."

export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
export FUNC_E2E_KUBECONFIG="${KUBECONFIG}"
export FUNC_E2E_NAMESPACE="${NAMESPACE:-$(oc project -q)}"

# The Route gives an HTTPS endpoint reachable from outside the cluster.
# In-cluster Tekton builds use the internal service address.
ROUTE_HOST=$(oc get route registry -n func-registry -o jsonpath='{.spec.host}')
export FUNC_E2E_REGISTRY="${FUNC_E2E_REGISTRY:-${ROUTE_HOST}/func-e2e}"
export FUNC_E2E_CLUSTER_REGISTRY="${FUNC_E2E_CLUSTER_REGISTRY:-registry.func-registry.svc:5000/func-e2e}"
export FUNC_E2E_REGISTRY_INSECURE=true
export FUNC_E2E_VERBOSE="${FUNC_E2E_VERBOSE:-true}"

# The Prow build root sets GOFLAGS=-mod=vendor; this repo has no vendor dir,
# so the go test below would fail.
unset GOFLAGS
if [[ -z "${FUNC_BIN:-}" ]]; then
  hack/openshift/build.sh --platform "$(go env GOOS)" "$(go env GOARCH)"
  FUNC_BIN="${PWD}/func_$(go env GOOS)_$(go env GOARCH)"
fi
export FUNC_E2E_BIN="${FUNC_BIN}"

# Tests log cluster CPU through kubectl (best effort); oc serves as one.
if ! command -v kubectl >/dev/null; then
  mkdir -p /tmp/bin
  ln -sf "$(command -v oc)" /tmp/bin/kubectl
  export PATH="/tmp/bin:${PATH}"
fi

# The tests hardcode the pack builder; downstream ships s2i. Swap it for this
# run only. Restore from a copy: e2e_podman_test.go has a real --builder=s2i,
# so a reverse sed would break it.
backup="$(mktemp -d)"
cp e2e/e2e_*.go "${backup}/"
trap 'cp "${backup}"/*.go e2e/ && rm -rf "${backup}"' EXIT
sed -i -e 's|"--builder", "pack"|"--builder", "s2i"|' -e 's|--builder=pack|--builder=s2i|' e2e/e2e_*.go

# Skipped: tests needing a Knative Eventing broker, the Kind in-cluster
# registry or a local container daemon, and the pack runs of the tests that
# loop over builders, which the sed above cannot reach. See the test map in
# README.md.
#
# The shared ldflags bake the same image references into the test binary as
# build.sh does into func: the test process itself starts the in-cluster
# dialer pod, which must use the downstream, non-root func-utils image (the
# compiled-in upstream one runs as root, rejected on OCP clusters, and
# deploys an unnamed deployer with knative, which this cluster lacks).
go test -tags e2e -count=1 -v -timeout 120m \
  -ldflags "$(bash hack/openshift/ldflags.sh)" \
  -skip 'TestMetadata_Subscriptions|TestMetadata_TriggerSync|TestCore_CredentialsDockerPusher|TestExpose_RouteAllBuilders|TestRemote_Deploy_InClusterRegistry|TestRemote_(Source|Ref|Dir)/pack' \
  ./e2e "$@"
