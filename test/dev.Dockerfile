# ===========================================
# Test image for test/dev.sh (Ubuntu)
# ===========================================
# These tests end processes, so they never run on a developer's own machine. Start
# the container as below: no --privileged, no --pid=host, no docker socket and no
# mount of a home folder, as they would open a way out of it.
#
#   docker build -f test/dev.Dockerfile -t dotfiles-dev-test . && docker run --rm --init dotfiles-dev-test
#
# One part: docker run --rm --init dotfiles-dev-test test/dev.sh servers

FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8

RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates jq tmux lsof perl procps \
 && rm -rf /var/lib/apt/lists/*

# A normal user: root could end the processes of anybody
RUN useradd -m -s /bin/bash tester

USER tester
WORKDIR /home/tester/dotfiles

COPY --chown=tester:tester . .

CMD ["test/dev.sh"]
