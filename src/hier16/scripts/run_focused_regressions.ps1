param(
    [int[]]$EncoderDepths = @(3, 4, 5),
    [switch]$SkipEncoder
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot

$iverilogCommand = Get-Command iverilog.exe -ErrorAction SilentlyContinue
$vvpCommand = Get-Command vvp.exe -ErrorAction SilentlyContinue
$pythonCommand = Get-Command python.exe -ErrorAction SilentlyContinue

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

if (-not $pythonCommand) {
    throw 'python.exe was not found on PATH.'
}
$python = $pythonCommand.Source

$buildDirectory = Join-Path $projectRoot 'build'
New-Item -ItemType Directory -Force -Path $buildDirectory | Out-Null

function Invoke-Simulation {
    param(
        [string]$Top,
        [string]$OutputName,
        [string[]]$Sources,
        [string[]]$ExtraArguments = @()
    )

    $output = Join-Path $buildDirectory $OutputName
    Write-Host "Compiling $Top"
    & $iverilog -g2012 -s $Top @ExtraArguments -o $output @Sources
    if ($LASTEXITCODE -ne 0) {
        throw "Icarus compilation failed for $Top."
    }

    Write-Host "Running $Top"
    & $vvp $output
    if ($LASTEXITCODE -ne 0) {
        throw "Simulation failed for $Top."
    }
}

Push-Location $projectRoot
try {
    Write-Host 'Running independent Python reference'
    & $python 'analysis\hier16_reference.py'
    if ($LASTEXITCODE -ne 0) {
        throw 'Python reference failed.'
    }

    Invoke-Simulation `
        -Top 'hier16_ingress_tb' `
        -OutputName 'focused_ingress.vvp' `
        -Sources @(
            'rtl\hier16_batch_fifo.sv',
            'rtl\hier16_event_router.sv',
            'tb\hier16_ingress_tb.sv'
        )

    Invoke-Simulation `
        -Top 'hier16_dfs_decoder_error_tb' `
        -OutputName 'focused_decoder_error.vvp' `
        -Sources @(
            'rtl\hier16_dfs_decoder.sv',
            'tb\hier16_dfs_decoder_error_tb.sv'
        )

    Invoke-Simulation `
        -Top 'hier16_node_backend_error_tb' `
        -OutputName 'focused_backend_error.vvp' `
        -Sources @(
            'rtl\hier16_node_backend.sv',
            'tb\hier16_node_backend_error_tb.sv'
        )

    Invoke-Simulation `
        -Top 'hier16_readout_reset_tb' `
        -OutputName 'focused_readout_reset.vvp' `
        -Sources @(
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
            'rtl\hier16_readout_system.sv',
            'tb\hier16_readout_reset_tb.sv'
        )

    Invoke-Simulation `
        -Top 'hier16_readout_recovery_tb' `
        -OutputName 'focused_readout_recovery.vvp' `
        -Sources @(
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
            'rtl\hier16_readout_system.sv',
            'tb\hier16_readout_recovery_tb.sv'
        )

    if (-not $SkipEncoder) {
        foreach ($depth in $EncoderDepths) {
            if ($depth -notin @(3, 4, 5)) {
                throw "Unsupported encoder DEPTH=$depth; choose 3, 4, or 5."
            }

            Invoke-Simulation `
                -Top 'hier16_dfs_encoder_tb' `
                -OutputName "focused_encoder_d$depth.vvp" `
                -ExtraArguments @(
                    '-P', "hier16_dfs_encoder_tb.DEPTH=$depth"
                ) `
                -Sources @(
                    'rtl\hier16_dfs_encoder.sv',
                    'tb\hier16_dfs_encoder_tb.sv'
                )
        }
    }
}
finally {
    Pop-Location
}

Write-Host 'Requested focused regressions passed.'
