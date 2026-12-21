# Test-runner image: Playwright (browsers included) plus the Docker CLI.
# Why: specs start and inspect app containers themselves (via the host's Docker socket), and
# the same image runs locally and in CI, so both see the same browser and tooling.

FROM docker:29.10.2-cli@sha256:cc8dfc3346c62e18fef4a763004e6a4a09edbe23c2796b5a531bc416fea27439 AS docker-cli

FROM mcr.microsoft.com/playwright:v1.66.1-noble@sha256:6e51ecafc37cbc4a35e851b5610767561f89e7f0de7d2e91032b74a24f854199

COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker

WORKDIR /e2e
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
