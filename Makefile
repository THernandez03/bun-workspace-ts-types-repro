.PHONY: compare-bun compare-pnpm compare-yarn compare-nub compare-all clean

compare-bun:
	cd comparison/bun && rm -rf node_modules web/node_modules bun.lock && BUN_INSTALL_CACHE_DIR=/tmp/bun-workspace-ts-types-repro-bun-cache bun install
	cd comparison/bun/web && ./node_modules/.bin/tsc

compare-pnpm:
	cd comparison/pnpm && rm -rf node_modules web/node_modules pnpm-lock.yaml && pnpm install --store-dir /tmp/bun-workspace-ts-types-repro-pnpm-store
	cd comparison/pnpm/web && ./node_modules/.bin/tsc

compare-yarn:
	cd comparison/yarn && rm -rf node_modules web/node_modules && YARN_CACHE_FOLDER=/tmp/bun-workspace-ts-types-repro-yarn-cache yarn install --no-lockfile
	cd comparison/yarn/web && ./node_modules/.bin/tsc

compare-nub:
	cd comparison/nub && rm -rf node_modules web/node_modules nub.lock && XDG_DATA_HOME=/tmp/bun-workspace-ts-types-repro-nub-data XDG_CACHE_HOME=/tmp/bun-workspace-ts-types-repro-nub-cache nub --cwd . install
	cd comparison/nub/web && ./node_modules/.bin/tsc

compare-all: compare-bun compare-pnpm compare-yarn compare-nub

clean:
	rm -rf comparison/*/node_modules comparison/*/web/node_modules comparison/*/bun.lock comparison/*/pnpm-lock.yaml comparison/*/nub.lock
