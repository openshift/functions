#!/usr/bin/env bash

# Shared -ldflags generator for downstream builds. build.sh uses it for the
# product binary; e2e.sh passes it to go test so the test binary - which
# starts the in-cluster dialer pod itself - gets the same image references
# baked in.
#
# Image defaults come from Dockerfile.func.rhel9.ci, the single source of
# truth for downstream image references: every ARG default is used unless the
# environment already provides the variable. CI-injected FUNC_UTILS_IMG and
# the Dockerfile's own build args at Konflux build time both win.
#
# Prints the go -ldflags string on stdout.

set -o errexit
set -o nounset
set -o pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

# Export ARG defaults from the CI Dockerfile unless the environment already
# sets them. Quotes are stripped, so ARG VERS="" exports an empty VERS.
while IFS='=' read -r var val; do
  if [ -z "${!var+x}" ]; then
    export "${var}=${val}"
  fi
done < <(grep '^ARG ' Dockerfile.func.rhel9.ci | sed -e 's/^ARG //' -e 's/"//g')

# Match the release metadata and helper image flags in the Makefile. Git
# metadata is optional when building from a source archive without .git.
vers="${VERS:-$(git describe --tags --match 'v*' 2>/dev/null || true)}"
kver="${KVER:-$(git describe --tags --match 'knative-*' 2>/dev/null || true)}"
hash="${HASH:-$(git rev-parse --short HEAD 2>/dev/null || true)}"
utils_image="${FUNC_UTILS_IMG:-ghcr.io/knative/func-utils:v2}"
ldflags="-w -s -X knative.dev/func/pkg/version.Vers=${vers}"
ldflags+=" -X knative.dev/func/pkg/version.Kver=${kver}"
ldflags+=" -X knative.dev/func/pkg/version.Hash=${hash}"
ldflags+=" -X knative.dev/func/pkg/k8s.SocatImage=${utils_image}"
ldflags+=" -X knative.dev/func/pkg/k8s.TarImage=${utils_image}"
ldflags+=" -X knative.dev/func/pkg/pipelines/tekton.FuncUtilImage=${utils_image}"

if [[ -n "${GIT_INIT_IMG:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/pipelines/tekton.GitInitImage=${GIT_INIT_IMG}"
fi
if [[ -n "${BASH_IMG:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/pipelines/tekton.BashImage=${BASH_IMG}"
fi
if [[ -n "${BUILDAH_IMG:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/pipelines/tekton.BuildahImage=${BUILDAH_IMG}"
fi

if [[ -n "${DEFAULT_GO_BUILDER_IMAGE:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/s2i.DefaultGoBuilder=${DEFAULT_GO_BUILDER_IMAGE}"
fi
if [[ -n "${DEFAULT_NODE_BUILDER_IMAGE:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/s2i.DefaultNodeBuilder=${DEFAULT_NODE_BUILDER_IMAGE}"
fi
if [[ -n "${DEFAULT_PYTHON_BUILDER_IMAGE:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/s2i.DefaultPythonBuilder=${DEFAULT_PYTHON_BUILDER_IMAGE}"
fi
if [[ -n "${DEFAULT_QUARKUS_BUILDER_IMAGE:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/s2i.DefaultQuarkusBuilder=${DEFAULT_QUARKUS_BUILDER_IMAGE}"
fi
if [[ -n "${DEFAULT_KAFKA_RUNTIME_IMAGE:-}" ]]; then
  ldflags+=" -X knative.dev/func/pkg/k8s.DefaultKafkaRuntimeImage=${DEFAULT_KAFKA_RUNTIME_IMAGE}"
fi

echo "${ldflags}"
