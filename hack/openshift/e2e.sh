#!/usr/bin/env bash
#
# Build func from this checkout and run the e2e suite on an OpenShift cluster
# with no Knative (raw deployer). Run cluster-prepare.sh first. See README.md.
#
# Environment (all optional):
#   FUNC_BIN        prebuilt func binary to run instead of make build
#   FUNC_UTILS_IMG  func-utils image baked into func (default: the downstream
#                   image pinned in Dockerfile.func.rhel9; Prow passes the PR's)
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

# The compiled-in upstream func-utils deploys an unnamed deployer with
# knative, which this cluster lacks; the git-sourced remote tests name none.
# The downstream image defaults to raw.
FUNC_UTILS_IMG="${FUNC_UTILS_IMG:-quay.io/redhat-user-workloads/ocp-serverless-tenant/functions-utils@$(sed -n 's/^ARG FUNC_UTILS_IMG=.*@//p' Dockerfile.func.rhel9)}"
BUILDAH_IMG="${BUILDAH_IMG:-quay.io/buildah/stable:v1.43.5-immutable}"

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
  make build FUNC_UTILS_IMG="${FUNC_UTILS_IMG}" BUILDAH_IMG="${BUILDAH_IMG}"
  FUNC_BIN="${PWD}/func"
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

# Build ldflags so the test binary uses the downstream func-utils image,
# mirroring what build.sh does for the func CLI binary.
test_ldflags=""
if [[ -n "${FUNC_UTILS_IMG:-}" ]]; then
  test_ldflags="-X knative.dev/func/pkg/k8s.SocatImage=${FUNC_UTILS_IMG}"
  test_ldflags+=" -X knative.dev/func/pkg/k8s.TarImage=${FUNC_UTILS_IMG}"
  test_ldflags+=" -X knative.dev/func/pkg/pipelines/tekton.FuncUtilImage=${FUNC_UTILS_IMG}"
fi

# Skipped: tests needing a Knative Eventing broker, the Kind in-cluster
# registry or a local container daemon, and the pack runs of the tests that
# loop over builders, which the sed above cannot reach. See the test map in
# README.md.
go test -tags e2e -count=1 -v -timeout 120m -ldflags "${test_ldflags}" \
  -skip 'TestMetadata_Subscriptions|TestMetadata_TriggerSync|TestCore_CredentialsDockerPusher|TestExpose_RouteAllBuilders|TestRemote_Deploy_InClusterRegistry|TestRemote_(Source|Ref|Dir)/pack' \
  ./e2e "$@"
