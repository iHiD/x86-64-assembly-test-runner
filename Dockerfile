FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
RUN apk add --no-cache coreutils gcc libc-dev make nasm python3
WORKDIR /opt/test-runner
COPY bin/run.sh bin/build-program.sh bin/run-program.sh bin/program-errors.sh bin/trace_lines.py bin/world_results.awk bin/
COPY program-support/ program-support/
COPY process_results.py ./
COPY debug.mac ./

# The runner's files that bin/build-program.sh links into every program are built once, here.
RUN for source in program-support/*.c; do \
        gcc -c -g -O2 -Wall -Wextra -fPIE -o "${source%.c}.o" "${source}" || exit 1; \
    done \
    && for source in program-support/*.asm; do \
        nasm -f elf64 -g -F dwarf -o "${source%.asm}.o" "${source}" || exit 1; \
    done
ENTRYPOINT ["/opt/test-runner/bin/run.sh"]
