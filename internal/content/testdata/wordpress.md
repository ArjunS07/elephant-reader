Last week I rewrote our *build* pipeline. Here is what changed.

## Why bother

The old setup took 14 minutes per run & failed about once a day.

![Build times before and after](https://example.com/wp-content/uploads/2026/11/graph.png "size:1024x576")

*Build times, in minutes*

### Steps

1. Cache the module downloads
2. Split tests by package
   
   - unit
   - integration
3. Run the linters in parallel

```
steps:
  - run: go test ./...
    env:
      GOFLAGS: -mod=readonly
```

| Stage | Before | After |
|-------|--------|-------|
| Lint  | 3m     | 40s   |
| Test  | 9m     | 4m    |

Questions? Email me or read [last month’s notes](https://example.com/2026/10/ci-notes/).

The post [Rewriting CI](https://example.com/p/fixture) appeared first on [Example Blog](https://example.com).
