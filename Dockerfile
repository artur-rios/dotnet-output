# The docs site of a .NET library: its Hugo site (docs/), built with a pinned Hugo release and the library's coverage
# report, and served by static-web-server. It is the image of the library's docs application (`<library>-docs` in
# the catalog, whose `repository` is the library and whose stack file is made from templates/stacks).
#
# The coverage report is not in the repository: it is the archive of the `coverage` check (`coverage-report/**`),
# which the pipeline hands to the deploy as an input (`deploy.inputs: [coverage]` in yggdrasil.yml), and
# scripts/deploy.sh copies into the build context's root before this builds. docs/hugo.toml mounts it:
#   [[module.mounts]]
#     source = 'coverage-report'
#     target = 'static/coverage-report'
# so the site serves it at <path>/coverage-report/.
#
# The build arguments are the stack file's (templates/stacks/site.yml), which scripts/deploy.sh feeds:
#   PUBLIC_HOST, PUBLIC_PATH   the address the site is served at, docs.<domain>/<library>: Hugo's baseURL is
#                    https://<host><path>/ (just <path>/ when there is no host). The proxy does not strip the
#                    path, so the files are put under it too. Leave the baseURL of docs/hugo.toml alone: this
#                    overrides it.
#   DOCS_DIR         the Hugo site's directory (default docs).
#   GIT_COMMIT, YGG_ENVIRONMENT   the commit and the environment this image is built for ({{ getenv
#                    "HUGO_GIT_COMMIT" }} and {{ getenv "HUGO_YGG_ENVIRONMENT" }} in a template: Hugo's getenv
#                    only allows names that start with HUGO_).
#
# The theme (Docsy: @docsy/theme in docs/package.json, themesDir = node_modules) is installed with `npm ci` from
# docs/package-lock.json.
#
# Hugo is the release from github.com/gohugoio/hugo (the extended build), fetched by version and checked against the
# release's checksum, on the pinned Node image (Debian). The hugomods/hugo images this file used stopped at Hugo
# 0.165.0 (their last tag is from 2026-08), and Docsy 0.19 needs Hugo 0.173.1 or newer. Hugo's own image
# (ghcr.io/gohugoio/hugo) is Alpine: its bundled Dart Sass is too old for Docsy's SCSS, and the sass-embedded package
# does not run there. Renovate follows the version (the comment above it), not the checksums: when it moves Hugo,
# copy the sha256 of the release's two linux archives (hugo_<version>_checksums.txt) into this file by hand.
#
# Docsy 0.17 and newer compile their SCSS with Dart Sass, which Hugo runs as `sass` from the PATH, and the image has
# none. It is the sass-embedded package of docs/package.json, pinned and hashed by the lock file like the theme, so the
# install puts it in node_modules/.bin, and the build puts that directory on the PATH.
FROM node:26.15.1-bookworm@sha256:46b1474ea201f33d5e7e48161021d9951de265d886ec0e638ebfb430ac3e84be AS build

# renovate: datasource=github-releases depName=gohugoio/hugo
ARG HUGO_VERSION=v0.174.0
ARG HUGO_SHA256_AMD64=39c0e752107a8c38249cc44d5202c702b449a691619f977c4d011bec052c8d02
ARG HUGO_SHA256_ARM64=403364b52817f753c4e14915b3f847e6ec4ece5c8628b21b8801c0cf1f7c7048
ARG TARGETARCH
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) sha256=$HUGO_SHA256_AMD64 ;; \
        arm64) sha256=$HUGO_SHA256_ARM64 ;; \
        *) echo "no pinned Hugo build for $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl --fail --silent --show-error --location --retry 3 -o /tmp/hugo.tar.gz \
        "https://github.com/gohugoio/hugo/releases/download/${HUGO_VERSION}/hugo_extended_${HUGO_VERSION#v}_linux-${TARGETARCH}.tar.gz"; \
    echo "$sha256  /tmp/hugo.tar.gz" | sha256sum --check --strict -; \
    tar -xzf /tmp/hugo.tar.gz -C /usr/local/bin hugo; \
    rm /tmp/hugo.tar.gz; \
    hugo version

WORKDIR /src
COPY . .

ARG DOCS_DIR=docs
# Fails here, saying so, when the deploy did not hand over the coverage report.
COPY coverage-report/ ${DOCS_DIR}/coverage-report/

ARG PUBLIC_HOST=
ARG PUBLIC_PATH=
ARG GIT_COMMIT=
ARG YGG_ENVIRONMENT=
ENV HUGO_GIT_COMMIT=${GIT_COMMIT} \
    HUGO_YGG_ENVIRONMENT=${YGG_ENVIRONMENT}

RUN set -eu; \
    cd "$DOCS_DIR"; \
    if [ -f package-lock.json ]; then npm ci; fi; \
    export PATH="$PWD/node_modules/.bin:$PATH"; \
    if [ -n "$PUBLIC_HOST" ]; then base="https://$PUBLIC_HOST$PUBLIC_PATH/"; else base="$PUBLIC_PATH/"; fi; \
    hugo --environment production --minify --gc --baseURL "$base" --destination /out

FROM joseluisq/static-web-server:2.44.4@sha256:9816c7236b4ff2b591f0866870943efd56887803bf6fd4e7d7195790933b58d9

# Declared again: an argument lives in the stage that declares it.
ARG PUBLIC_PATH=
ARG GIT_COMMIT=
ARG YGG_ENVIRONMENT=

# The server has no shell, so nothing is run here: the site is copied under its path, and /healthz is a file of
# its own at the root. Port 8080, a numeric non-root user.
COPY --from=build /out/ /public${PUBLIC_PATH}/
COPY <<EOF /public/healthz
ok
EOF

# Hugo writes 404.html at the site's root (under the path): an address the site does not have is a 404.
ENV SERVER_PORT=8080 \
    SERVER_ROOT=/public \
    SERVER_ERROR_PAGE_404=/public${PUBLIC_PATH}/404.html

LABEL org.opencontainers.image.revision="${GIT_COMMIT}" \
      yggdrasil.built-for="${YGG_ENVIRONMENT}"

USER 65532:65532
EXPOSE 8080
