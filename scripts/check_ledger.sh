#!/usr/bin/env bash

# 5-phase CI quality gate for the payment ledger pipeline.

failures=0

check_structure() {
    local required_dirs=("batches" "scripts" "tests/sample_batches")
    local dir

    echo "=== Phase 1: Repository Structure ==="
    for dir in "${required_dirs[@]}"; do
        if [[ -d "$dir" ]]; then
            echo "[PASS] Directory exists: $dir"
        else
            echo "[FAIL] Missing directory: $dir" >&2
            ((failures++))
        fi
    done

    if [[ -f "tests/expected_output.txt" ]]; then
        echo "[PASS] File exists: tests/expected_output.txt"
    else
        echo "[FAIL] Missing file: tests/expected_output.txt" >&2
        ((failures++))
    fi
}

check_scripts() {
    local script shebang
    local script_files

    echo "=== Phase 2: Script Hygiene & Syntax ==="
    shopt -s nullglob
    script_files=(scripts/*.sh)
    shopt -u nullglob

    if (( ${#script_files[@]} == 0 )); then
        echo "[FAIL] No shell scripts found in scripts/" >&2
        ((failures++))
        return
    fi

    for script in "${script_files[@]}"; do
        IFS= read -r shebang < "$script"
        shebang="${shebang%$'\r'}"
        if [[ "$shebang" == "#!/usr/bin/env bash" || "$shebang" == "#!/bin/bash" ]]; then
            echo "[PASS] Valid shebang in $script ($shebang)"
        else
            echo "[FAIL] Invalid or missing bash shebang in $script: '$shebang'" >&2
            ((failures++))
        fi

        if [[ -x "$script" ]]; then
            echo "[PASS] Executable permission set on $script"
        else
            echo "[FAIL] Missing executable permission on $script" >&2
            ((failures++))
        fi

        if bash -n "$script"; then
            echo "[PASS] Syntax check passed for $script"
        else
            echo "[FAIL] Syntax error detected in $script" >&2
            ((failures++))
        fi
    done
}

check_secrets() {
    local matches
    local status

    echo "=== Phase 3: Secret Scan ==="
    if [[ ! -d "batches" || ! -d "scripts" ]]; then
        echo "[FAIL] Cannot run secret scan: batches/ or scripts/ missing" >&2
        ((failures++))
        return
    fi

    matches=$(grep -rnE --exclude="check_ledger.sh" "(CARD_NUMBER=|CVV=|SECRET_KEY=)" batches/ scripts/)
    status=$?

    if (( status == 0 )); then
        echo "[FAIL] Potential hardcoded secret detected:" >&2
        echo "$matches" >&2
        ((failures++))
    elif (( status == 1 )); then
        echo "[PASS] No hardcoded secrets found in batches/ or scripts/"
    else
        echo "[FAIL] Secret scan command failed with status $status" >&2
        ((failures++))
    fi
}

check_batches() {
    local csv_files csv line_num
    local tx_id category status amount extra
    local csv_ok

    echo "=== Phase 4: CSV Schema Validation ==="
    shopt -s nullglob
    csv_files=(batches/*.csv)
    shopt -u nullglob

    if (( ${#csv_files[@]} == 0 )); then
        echo "[FAIL] No CSV files found in batches/" >&2
        ((failures++))
        return
    fi

    for csv in "${csv_files[@]}"; do
        if [[ ! -s "$csv" ]]; then
            echo "[FAIL] Batch file is empty or missing: $csv" >&2
            ((failures++))
            continue
        fi

        csv_ok=1
        line_num=0
        while IFS=, read -r tx_id category status amount extra || [[ -n "$tx_id$category$status$amount$extra" ]]; do
            ((line_num++))
            if [[ -z "$tx_id" || -z "$category" || -n "$extra" ]]; then
                echo "[FAIL] $csv line $line_num: Expected exactly 4 non-empty columns" >&2
                ((failures++))
                csv_ok=0
                continue
            fi

            if [[ ! "$status" =~ ^(APPROVED|DECLINED|FLAGGED)$ ]]; then
                echo "[FAIL] $csv line $line_num: Invalid STATUS '$status' (expected APPROVED, DECLINED, or FLAGGED)" >&2
                ((failures++))
                csv_ok=0
            fi

            if [[ ! "$amount" =~ ^[0-9]+$ ]]; then
                echo "[FAIL] $csv line $line_num: Invalid AMOUNT '$amount' (expected positive integer)" >&2
                ((failures++))
                csv_ok=0
            fi
        done < "$csv"

        if (( csv_ok == 1 )); then
            echo "[PASS] Valid CSV schema: $csv ($line_num rows)"
        fi
    done
}

check_functional_test() {
    local diff_output

    echo "=== Phase 5: Automated Functional Test ==="
    if [[ ! -x "./scripts/generate_ledger.sh" || ! -d "tests/sample_batches" || ! -f "tests/expected_output.txt" ]]; then
        echo "[FAIL] Cannot run functional test: missing generator script or test fixtures" >&2
        ((failures++))
        return
    fi

    if diff_output=$(diff -u <(./scripts/generate_ledger.sh tests/sample_batches) tests/expected_output.txt 2>&1); then
        echo "[PASS] Functional diff test matched tests/expected_output.txt"
    else
        echo "[FAIL] Functional diff test failed:" >&2
        echo "$diff_output" >&2
        ((failures++))
    fi
}

check_structure
check_scripts
check_secrets
check_batches
check_functional_test

if (( failures == 0 )); then
    echo "RESULT: ALL CHECKS PASSED!"
    exit 0
else
    echo "RESULT: $failures CHECK(S) FAILED!" >&2
    exit 1
fi
