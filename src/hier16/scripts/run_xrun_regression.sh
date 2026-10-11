#!/usr/bin/env bash
set -euo pipefail

# Xcelium regression for a Linux Cadence environment.
#
# Environment overrides:
#   DEPTHS="3 4 5"       system/encoder depths
#   QUICK=1              omit every system full-frame case
#   RUN_FOCUSED=0        run only end-to-end system tests
#   SKIP_ENCODER=1       omit standalone encoder tests
#   CORE_PPA=1           disable metrics and wide stalled-payload checker
#   XRUN_FILELIST=...    override for PDK SRAM model/adapter regression
#   ACCESS=1             enable read/write/connectivity debug access
#
# This uses the technology-neutral SRAM models. A macro-model regression must
# additionally compile the PDK adapter/models and define
# HIER16_USE_SRAM_MACROS.

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

if ! command -v xrun >/dev/null 2>&1; then
    echo "ERROR: xrun is not available on PATH." >&2
    exit 127
fi

depths=${DEPTHS:-"3 4 5"}
quick=${QUICK:-0}
run_focused=${RUN_FOCUSED:-1}
skip_encoder=${SKIP_ENCODER:-0}
core_ppa=${CORE_PPA:-0}
xrun_filelist=${XRUN_FILELIST:-filelists/hier16_rtl.f}
access=${ACCESS:-0}

case "$core_ppa" in
    0|1) ;;
    *) echo "ERROR: CORE_PPA must be 0 or 1 (got ${core_ppa})" >&2; exit 2 ;;
esac

mkdir -p build/xrun

access_args=()
if [[ "$access" == "1" ]]; then
    access_args=(-access +rwc)
fi

if [[ ! -f "$xrun_filelist" ]]; then
    echo "ERROR: XRUN_FILELIST does not exist: $xrun_filelist" >&2
    exit 2
fi

run_test() {
    local top=$1
    local tag=$2
    local tb_file=$3
    local pass_text=$4
    shift 4

    local run_dir="build/xrun/${tag}.d"
    local log_file="build/xrun/${tag}.log"

    echo "[xrun] ${tag}"
    xrun -64bit -sv -licqueue -errormax 1 \
        -f "$xrun_filelist" \
        "$tb_file" \
        -top "$top" \
        -xmlibdirname "$run_dir" \
        -l "$log_file" \
        "${access_args[@]}" \
        "$@"

    if ! grep -Fq "$pass_text" "$log_file"; then
        echo "ERROR: PASS marker not found in ${log_file}: ${pass_text}" >&2
        exit 1
    fi
}

for depth in $depths; do
    case "$depth" in
        3|4|5) ;;
        *) echo "ERROR: unsupported DEPTH=${depth}" >&2; exit 2 ;;
    esac

    run_full=1
    if [[ "$quick" == "1" ]]; then
        run_full=0
    fi

    side=$((1 << (2 * depth)))
    run_test hier16_readout_system_tb "system_d${depth}" \
        tb/hier16_readout_system_tb.sv \
        "ALL END-TO-END TESTS PASSED depth=${depth} side=${side}" \
        -defparam "hier16_readout_system_tb.DEPTH=${depth}" \
        -defparam "hier16_readout_system_tb.RUN_FULL=${run_full}" \
        -defparam "hier16_readout_system_tb.DUT_ENABLE_METRICS=$((1-core_ppa))" \
        -defparam "hier16_readout_system_tb.DUT_ENABLE_STALLED_PAYLOAD_CHECK=$((1-core_ppa))"
done

if [[ "$run_focused" == "1" ]]; then
    run_test hier16_ingress_tb ingress \
        tb/hier16_ingress_tb.sv \
        "ALL INGRESS TESTS PASSED"

    run_test hier16_dfs_decoder_error_tb decoder_error \
        tb/hier16_dfs_decoder_error_tb.sv \
        "ALL DECODER ERROR-RECOVERY TESTS PASSED"

    run_test hier16_node_backend_error_tb backend_error \
        tb/hier16_node_backend_error_tb.sv \
        "ALL NODE-BACKEND ERROR-RECOVERY TESTS PASSED"

    run_test hier16_readout_reset_tb reset_abort \
        tb/hier16_readout_reset_tb.sv \
        "ALL READOUT RESET-ABORT TESTS PASSED"

    run_test hier16_readout_recovery_tb frame_recovery \
        tb/hier16_readout_recovery_tb.sv \
        "ALL READOUT FRAME-RECOVERY TESTS PASSED"

    if [[ "$skip_encoder" != "1" ]]; then
        for depth in $depths; do
            side=$((1 << (2 * depth)))
            run_test hier16_dfs_encoder_tb "encoder_d${depth}" \
                tb/hier16_dfs_encoder_tb.sv \
                "ALL TESTS PASSED: DEPTH=${depth} SIDE=${side}" \
                -defparam "hier16_dfs_encoder_tb.DEPTH=${depth}"
        done
    fi
fi

echo "All requested Xcelium regressions passed."
