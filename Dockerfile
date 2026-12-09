FROM ubuntu:24.04 as builder
RUN apt -y update
RUN apt install -y \
    clang \
    git \
    autoconf \
    rustup \
    ruby \
    libatomic1 \
    make
RUN adduser --disabled-password user
USER user
RUN rustup default 1.85

FROM builder as build
WORKDIR /app
# REV: Update default gems list at cff4c8db7804a1b59c7295d180ffb4 [ci skip] 2026-12-09T05:19:40Z
ENV RUBY_REVISION=8dd9e866bc43f7b3d5fce87bf90e88fac0506482
RUN git init ruby
WORKDIR /app/ruby
RUN git remote add origin https://github.com/ruby/ruby.git
RUN git fetch --depth=1 origin "$RUBY_REVISION"
RUN git reset --hard FETCH_HEAD
RUN ./autogen.sh
RUN ./configure --prefix=/usr/local --enable-zjit=dev --disable-yjit --disable-install-doc
RUN make -sj $(nproc)
USER root
RUN make install
USER user

# For compiling in the browser: Ruby+ZJIT cross-compiled as a static
# aarch64-linux-musl binary, plus unkernel (Linux compiled to WebAssembly) to
# run it in the page. new-details.sh updates this RUBY_REVISION too.
FROM nixos/nix as browser
ENV RUBY_REVISION=907db7b027cf38c225445f53af4551c412c251ec
WORKDIR /app
COPY browser/build.sh browser/build.sh
RUN bash browser/build.sh "$RUBY_REVISION" /out

FROM ubuntu:24.04 as server_builder

FROM server_builder as explorer
COPY --from=build /usr/local /usr/local
COPY website/ /app/website
COPY --from=browser /out/ /app/website/browser/
WORKDIR /app
EXPOSE 8081
ENTRYPOINT ["ruby", "website/server.rb"]
