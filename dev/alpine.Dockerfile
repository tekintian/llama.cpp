FROM alpine:3.20 AS builder
RUN apk add --no-cache build-base cmake git musl-dev libstdc++-dev ninja
WORKDIR /src
COPY . .
RUN cmake -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DGGML_NATIVE=OFF \
        -DGGML_BLAS=ON -DGGML_BLAS_VENDOR=OpenBLAS \
        -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
    && cmake --build build -t llama-server -j "$(nproc)"

FROM alpine:3.20
RUN apk add --no-cache libstdc++ openblas
COPY --from=builder /src/build/bin/llama-server /usr/local/bin/llama-server
COPY start.sh /usr/local/bin/start.sh
RUN chmod +x /usr/local/bin/start.sh
EXPOSE 8080
ENTRYPOINT ["start.sh"]
