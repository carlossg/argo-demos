FROM mcr.microsoft.com/playwright:v1.66.0-noble

ARG TARGETARCH
ARG KUBECTL_VERSION=v1.32.3
ARG ARGO_ROLLOUTS_VERSION=v1.8.2

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    espeak-ng \
    ffmpeg \
    gh \
    unzip \
  && rm -rf /var/lib/apt/lists/*

# Install bun
ENV BUN_INSTALL=/usr/local
RUN curl -fsSL https://bun.sh/install | bash

# Install kubectl & kubectl-argo-rollouts
RUN ARCH="${TARGETARCH:-amd64}" \
  && curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl" -o /usr/local/bin/kubectl \
  && chmod +x /usr/local/bin/kubectl \
  && curl -fsSL "https://github.com/argoproj/argo-rollouts/releases/download/${ARGO_ROLLOUTS_VERSION}/kubectl-argo-rollouts-linux-${ARCH}" -o /usr/local/bin/kubectl-argo-rollouts \
  && chmod +x /usr/local/bin/kubectl-argo-rollouts

WORKDIR /workspace
COPY --chown=1001:1001 package.json ./
RUN bun install && chown -R 1001:1001 /workspace
COPY --chown=1001:1001 . .

USER 1001
ENTRYPOINT ["bun", "run"]
CMD ["record-demo.ts"]
