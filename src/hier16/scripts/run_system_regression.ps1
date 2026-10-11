param(
    [int[]]$Depths = @(3, 4, 5),
    [switch]$Quick,
    [switch]$CorePpa
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot

$iverilogCommand = Get-Command iverilog.exe -ErrorAction SilentlyContinue
$vvpCommand = Get-Command vvp.exe -ErrorAction SilentlyContinue

$iverilog = if ($iverilogCommand) {
    $iverilogCommand.Source
} elseif (Test-Path 'C:\iverilog\bin\iverilog.exe') {
    'C:\iverilog\bin\iverilog.exe'
} else {
    throw 'iverilog.exe was not found on PATH or at C:\iverilog\bin.'
}

$vvp = if ($vvpCommand) {
    $vvpCommand.Source
} elseif (Test-Path 'C:\iverilog\bin\vvp.exe') {
    'C:\iverilog\bin\vvp.exe'
} else {
    throw 'vvp.exe was not found on PATH or at C:\iverilog\bin.'
}

$rtlFiles = @(
    'rtl\hier16_batch_fifo.sv',
    'rtl\hier16_event_router.sv',
    'rtl\hier16_sram_1r1w.sv',
    'rtl\hier16_leaf_spatial_bank.sv',
    'rtl\hier16_leaf_store.sv',
    'rtl\hier16_dirty_directory.sv',
    'rtl\hier16_tree_builder.sv',
    'rtl\hier16_sram_1rw.sv',
    'rtl\hier16_summary_store.sv',
    'rtl\hier16_node_backend.sv',
    'rtl\hier16_dfs_encoder.sv',
    'rtl\hier16_dfs_decoder.sv',
    'rtl\hier16_readout_system.sv'
)

$buildDirectory = Join-Path $projectRoot 'build'
New-Item -ItemType Directory -Force -Path $buildDirectory | Out-Null

Push-Location $projectRoot
try {
    foreach ($depth in $Depths) {
        if ($depth -notin @(3, 4, 5)) {
            throw "Unsupported DEPTH=$depth; choose 3, 4, or 5."
        }

        $runFull = if ($Quick) { 0 } else { 1 }
        $enableMetrics = if ($CorePpa) { 0 } else { 1 }
        $enableStalledPayloadCheck = if ($CorePpa) { 0 } else { 1 }
        $output = Join-Path $buildDirectory "system_d$depth.vvp"
        $arguments = @(
            '-g2012',
            '-s', 'hier16_readout_system_tb',
            '-P', "hier16_readout_system_tb.DEPTH=$depth",
            '-P', "hier16_readout_system_tb.RUN_FULL=$runFull",
            '-P', "hier16_readout_system_tb.DUT_ENABLE_METRICS=$enableMetrics",
            '-P', "hier16_readout_system_tb.DUT_ENABLE_STALLED_PAYLOAD_CHECK=$enableStalledPayloadCheck",
            '-o', $output
        ) + $rtlFiles + @('tb\hier16_readout_system_tb.sv')

        Write-Host "Compiling end-to-end DEPTH=$depth RUN_FULL=$runFull CORE_PPA=$CorePpa"
        & $iverilog @arguments
        if ($LASTEXITCODE -ne 0) {
            throw "Icarus compilation failed for DEPTH=$depth."
        }

        Write-Host "Running end-to-end DEPTH=$depth"
        & $vvp $output
        if ($LASTEXITCODE -ne 0) {
            throw "Simulation failed for DEPTH=$depth."
        }
    }
}
finally {
    Pop-Location
}

Write-Host 'Requested system regressions passed.'
