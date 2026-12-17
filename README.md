# GenieX Benchmark

Static inference benchmark dashboard for CPU, GPU, NPU and hybrid backends.

## GitHub Pages

In Settings > Pages, select Deploy from a branch, main, / (root), and Save.
Expected URL: https://cenzwong.github.io/GenieX-Benchmark/

## Publish results

1. Upload JSON or CSV results under data/runs/<run-id>/.
2. Add an entry to the runs array in data/index.json. Paths are relative to data/index.json.
3. Commit the changes. The dashboard loads registered datasets automatically.

Example registry (illustrative only):

```json
{
  "schemaVersion": 1,
  "runs": [
    {
      "id": "2026-12-16-snapdragon-x",
      "date": "2026-12-16",
      "processor": "Snapdragon X X1-26-100",
      "memoryGB": 32,
      "runtime": "GenieX",
      "runtimeVersion": "0.13.0",
      "results": "runs/2026-12-16-snapdragon-x/results.json"
    }
  ]
}
```

JSON may be an array or an object containing a results, records, cells or benchmarks array. CSV should have a header row. Recommended columns: model, quantization, backend, plugin, prompt_tokens, generation_tokens, ttft_ms, prefill_tps, decode_tps, status, exit_code. Status should be success, failed, unsupported or unknown. Missing metrics remain blank. TTFT is in milliseconds; throughput is in tokens per second. Register either CSV or JSON for a run, not both, to avoid duplicate records.

Local files can also be imported directly in the dashboard. They are not uploaded to a server. Remove private paths and sensitive information before publishing results or logs.

Compare matching workloads, quantization and hardware. The registry includes measured runs and a **separately labelled synthetic fixture** for UI testing. The synthetic demo is excluded from All measured datasets and is never merged with published measurements.

## Context sweep

Open the [synthetic context-sweep demo](https://cenzwong.github.io/GenieX-Benchmark/?demo=1) to preview the feature. The 180 synthetic records are not measurements and must not be used to assess hardware performance.

The slider selects an actual recorded prompt length. Muted dots and directional paths show other lengths from the same run, model, quantization, plugin, backend, generation length, repetitions and configured context capacity. Axes remain fixed while scrubbing. Repeated successful values are represented by their median. Missing or failed tests interrupt paths. Relative mode compares each point to the CPU median **at that same prompt length**. The matrix, statistics, model details and CSV export follow the active prompt length.

Run the existing PowerShell script with either a single prompt length or an array:

```powershell
.\scripts\benchmark-all.ps1 -PromptTokens 512
.\scripts\benchmark-all.ps1 -PromptTokens 512,1024,2048,4096,8192 -GenerateTokens 128 -Repetitions 3 -ContextSize 16384
```

The optional ContextSize argument passes `-c` to geniex-bench. Check your installed version's help for support and a context capacity appropriate to your models; omit it to retain runtime-default behavior. The script records the requested prompt length and context capacity, uses unique per-length logs, and exports all lengths in a single results file. As before, place geniex-bench.exe next to the script. Register your real results as a new measured run; do not overwrite the demo fixture.

