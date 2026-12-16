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

Compare matching workloads, quantization and hardware. No synthetic benchmark results are included. The initial registry is intentionally empty. Actual exporter compatibility needs verification with real output files.
