#!/usr/bin/env bash
#
# Prepare an OpenShift cluster for e2e.sh: install OpenShift Pipelines and the
# Custom Metrics Autoscaler (KEDA with the HTTP add-on) on the cluster of the
# current oc context, then create and switch to a fresh test namespace.
# Safe to re-run. See README.md.
#
# Must not source hack/common.sh: that script overwrites KUBECONFIG.

set -o errexit -o nounset -o pipefail
cd "$(dirname "$0")/deploy"

# Run a command until it succeeds. A freshly installed operator serves its
# CRDs and resources late. Tries are quiet; the last one shows its error.
retry() {
  for _ in $(seq 30); do
    "$@" >/dev/null 2>&1 && return
    sleep 10
  done
  "$@"
}

# ── In-cluster registry ───────────────────────────────────────────────
# Deploy a local registry:2 with TLS via the Service CA operator so the
# e2e suite pushes images over HTTPS instead of relying on ttl.sh.
oc apply -f registry.yaml
retry oc get secret registry-tls -n func-registry
retry oc wait -n func-registry deployment/registry \
  --for=condition=Available --timeout=30s

ROUTE_HOST=$(oc get route registry -n func-registry -o jsonpath='{.spec.host}')
echo "Registry route: ${ROUTE_HOST}"

# Tell CRI-O to treat the in-cluster registry as insecure (self-signed
# Service CA cert). The MCO rolls this out to every worker node; start it
# now so it progresses while Pipelines and KEDA install.
# A hosted control plane (HyperShift, ROSA HCP) runs no MCO in the cluster:
# the patch would reach no node and mcp/worker does not exist. There the
# nodes must trust the registry Route's certificate already, as they do on
# ROSA, whose router serves a public one.
topology=$(oc get infrastructure cluster -o jsonpath='{.status.controlPlaneTopology}')
if [[ "${topology}" == External ]]; then
  echo "Hosted control plane: not marking ${ROUTE_HOST} insecure on the nodes; they must trust its certificate"
else
  oc patch image.config.openshift.io/cluster --type=merge -p \
    "{\"spec\":{\"registrySources\":{\"insecureRegistries\":[\"${ROUTE_HOST}\",\"registry.func-registry.svc:5000\"]}}}"
fi

# ── Pipelines & KEDA ─────────────────────────────────────────────────
oc apply -f pipelines-subscription.yaml -f cma-subscription.yaml

# Ready implies the CSV, the controller and the webhook are up. The CSV can
# succeed before the CRDs exist (openshift/functions#61), so wait on them too.
retry oc wait tektonpipeline/pipeline --for=condition=Ready --timeout=30s
retry oc wait crd/pipelineruns.tekton.dev crd/tasks.tekton.dev \
  --for=condition=Established --timeout=30s

# Tekton Results' TaskRun finalizer races namespace deletion and hangs suite
# cleanup. The field is "result", singular; "results" is ignored.
oc patch tektonconfig config --type=merge -p '{"spec":{"result":{"disabled":true}}}'

# The apply fails until the KedaController CRD exists. The operator's own
# deployment is in openshift-keda too, so wait on each operand by name:
# "oc wait deployment --all" can pass before they are created.
retry oc apply --server-side --force-conflicts -f keda-controller.yaml
for d in keda-operator keda-metrics-apiserver keda-admission \
  keda-add-ons-http-operator keda-add-ons-http-interceptor keda-add-ons-http-scaler; do
  retry oc wait -n openshift-keda "deployment/${d}" --for=condition=Available --timeout=30s
done

# Wait for the MCO to finish rolling the insecure-registry config to all
# worker nodes. The MCO was kicked off earlier; most of the rollout ran
# in parallel with the Pipelines/KEDA install above.
if [[ "${topology}" != External ]]; then
  oc wait mcp/worker --for=condition=Updated --timeout=30m
fi

ns="${TEST_NAMESPACE:-func-e2e-$(printf '%04x%04x' "${RANDOM}" "${RANDOM}")}"
oc new-project "${ns}" >/dev/null 2>&1 || oc project "${ns}"
echo "Cluster ready. Current project: ${ns}"
