# A one-use computer (docs/computer.md): a screen, a browser and the usual tools, for
# one piece of work. Built on the person's own Mac by AgentBar (ComputerImage.swift),
# never pulled ready-made. A change to any file here is a new version of the image.
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

# The last line of it: nothing inside becomes root, there is no setuid program to try.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      xvfb openbox chromium \
      fonts-dejavu-core fonts-liberation fonts-noto-color-emoji \
      python3 python3-xlib python3-pil \
      nodejs git ca-certificates curl procps nftables \
 && apt-get clean \
 && find /var/lib/apt/lists /usr/share/doc /usr/share/man -type f -delete \
 && useradd --uid 1000 --create-home --shell /bin/bash computer \
 && find / -xdev -perm /6000 -type f -exec chmod a-s {} +

# npm as its makers ship it: Debian's brings two hundred packages with it.
RUN curl -fsSL -o /tmp/npm.tgz https://registry.npmjs.org/npm/-/npm-10.9.11.tgz \
 && echo "3ffefbb855a4fe1789b2bb94b529a3e8cd2f16b2a8b87cdef4c0a3c2085983ff  /tmp/npm.tgz" | sha256sum --check --quiet \
 && mkdir -p /usr/local/lib/node_modules/npm \
 && tar -xzf /tmp/npm.tgz -C /usr/local/lib/node_modules/npm --strip-components=1 --no-same-owner \
 && ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
 && rm /tmp/npm.tgz

COPY browser.json /etc/chromium/policies/managed/agentbar.json
COPY openbox.xml /etc/xdg/openbox/rc.xml
COPY --chmod=755 computer-desk computer-fence /usr/local/bin/

ENV LANG=C.UTF-8 HOME=/home/computer DISPLAY=:0 XDG_RUNTIME_DIR=/tmp npm_config_update_notifier=false PYTHONDONTWRITEBYTECODE=1
USER 1000:1000
WORKDIR /home/computer
ENTRYPOINT ["/usr/local/bin/computer-desk"]
