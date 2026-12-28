'use strict';
// Tests for installer/ollamaSetup.js. Run with `node installer/test/ollamaSetup.test.js`.
// Every external call (spawnSync/spawn/https.get) is faked - this never downloads ~5GB or runs a
// real Windows installer, per the module's own stated DI convention.

const assert = require('assert');
const EventEmitter = require('events');
const {
    isOllamaInstalled, getOllamaVersion, isModelPulled, runOllamaInstallerSilently, ensureOllamaAndModel,
    pickModelForHardware, pullModel, MODEL_NAME, SMALL_MODEL_NAME,
} = require('../ollamaSetup');

let passed = 0;
function test(name, fn) {
    try {
        const result = fn();
        if (result && typeof result.then === 'function') {
            return result.then(() => { passed++; console.log(`ok   - ${name}`); })
                .catch((err) => { console.error(`FAIL - ${name}`); console.error(err); process.exitCode = 1; });
        }
        passed++;
        console.log(`ok   - ${name}`);
    } catch (err) {
        console.error(`FAIL - ${name}`);
        console.error(err);
        process.exitCode = 1;
    }
    return Promise.resolve();
}

function fakeSpawnSync({ status = 0, stdout = '', error = null } = {}) {
    return () => ({ status, stdout, error });
}

// Minimal fake child process: a real EventEmitter with stdout/stderr sub-emitters, closes async.
function fakeSpawn({ exitCode = 0, stdoutLines = [] } = {}) {
    return () => {
        const child = new EventEmitter();
        child.stdout = new EventEmitter();
        child.stderr = new EventEmitter();
        setImmediate(() => {
            for (const line of stdoutLines) child.stdout.emit('data', Buffer.from(line));
            child.emit('close', exitCode);
        });
        return child;
    };
}

// Fake https.get: no real network. `behavior` returns a plain response-shape object.
function fakeHttpsGet(behavior) {
    return (url, callback) => {
        const response = new EventEmitter();
        response.headers = behavior.headers || {};
        response.statusCode = behavior.statusCode;
        response.pipe = (stream) => { setImmediate(() => stream.emit('finish')); return stream; };
        setImmediate(() => callback(response));
        const request = new EventEmitter();
        return request;
    };
}

async function main() {
    await test('isOllamaInstalled returns true when the real CLI call exits 0', () => {
        assert.strictEqual(isOllamaInstalled(fakeSpawnSync({ status: 0 })), true);
    });

    await test('getOllamaVersion parses the real "ollama version is X.Y.Z" output format', () => {
        const version = getOllamaVersion(fakeSpawnSync({ status: 0, stdout: 'ollama version is 0.40.22\n' }));
        assert.strictEqual(version, '0.40.22');
    });

    await test('getOllamaVersion returns null when the CLI call errors (never fabricates a version)', () => {
        assert.strictEqual(getOllamaVersion(fakeSpawnSync({ error: new Error('not found') })), null);
    });

    await test('isOllamaInstalled returns false when the command errors (not on PATH at all)', () => {
        assert.strictEqual(isOllamaInstalled(fakeSpawnSync({ error: new Error('ENOENT') })), false);
    });

    await test('isModelPulled returns true when "ollama list" output contains the model name', () => {
        assert.strictEqual(
            isModelPulled('qwen3:8b', fakeSpawnSync({ status: 0, stdout: 'NAME         SIZE\nqwen3:8b    5.2 GB\n' })),
            true
        );
    });

    await test('isModelPulled returns false when the model is not in the list', () => {
        assert.strictEqual(
            isModelPulled('qwen3:8b', fakeSpawnSync({ status: 0, stdout: 'NAME         SIZE\nllama3:8b   4.7 GB\n' })),
            false
        );
    });

    await test('pickModelForHardware picks the large model on a capable machine (16GB+/6+cores)', () => {
        assert.strictEqual(
            pickModelForHardware({ totalMemBytes: 32 * 1024 * 1024 * 1024, cpuCount: 8 }),
            MODEL_NAME
        );
    });

    await test('pickModelForHardware picks the small model when RAM is below the threshold', () => {
        assert.strictEqual(
            pickModelForHardware({ totalMemBytes: 8 * 1024 * 1024 * 1024, cpuCount: 8 }),
            SMALL_MODEL_NAME
        );
    });

    await test('pickModelForHardware picks the small model when CPU core count is below the threshold', () => {
        assert.strictEqual(
            pickModelForHardware({ totalMemBytes: 32 * 1024 * 1024 * 1024, cpuCount: 2 }),
            SMALL_MODEL_NAME
        );
    });

    await test('pickModelForHardware picks the small model on missing/invalid hardware signals (never crashes, never guesses up)', () => {
        assert.strictEqual(pickModelForHardware({}), SMALL_MODEL_NAME);
        assert.strictEqual(pickModelForHardware({ totalMemBytes: undefined, cpuCount: undefined }), SMALL_MODEL_NAME);
    });

    await test('runOllamaInstallerSilently reports success on a clean exit code', () => {
        assert.strictEqual(runOllamaInstallerSilently('C:\\fake\\OllamaSetup.exe', fakeSpawnSync({ status: 0 })), true);
    });

    // The download/install step is skipped when Ollama is already present, but the model pull
    // itself always runs (no isModelPulled gate - see ollamaSetup.js's own header note on the
    // false-positive risk from a leftover manifest of a partial/interrupted pull) and is expected
    // to finish quickly via its own idempotent behavior when the model is genuinely already there.
    await test('ensureOllamaAndModel skips the Ollama download/install when already present, but still always calls pull (idempotent, confirms the model is genuinely usable)', async () => {
        const logs = [];
        let pullWasCalled = false;
        const status = await ensureOllamaAndModel({
            spawnSyncFn: fakeSpawnSync({ status: 0, stdout: 'qwen3:8b  5.2 GB' }),
            spawnFn: () => { pullWasCalled = true; return fakeSpawn({ exitCode: 0, stdoutLines: ['success\n'] })(); },
            log: (msg) => logs.push(msg),
            modelName: 'qwen3:8b', // pinned - the real pick depends on THIS machine's hardware, not the fake's
        });
        assert.strictEqual(status.ollamaInstalled, true);
        assert.strictEqual(status.modelPulled, true);
        assert.deepStrictEqual(status.manualStepsNeeded, []);
        assert.ok(logs.some((l) => l.includes('already installed')));
        assert.strictEqual(pullWasCalled, true, 'pull must always run, never skipped on ollama list alone');
    });

    await test('ensureOllamaAndModel pulls the model when Ollama is present but the model is not', async () => {
        const logs = [];
        let spawnSyncCallCount = 0;
        const status = await ensureOllamaAndModel({
            spawnSyncFn: () => {
                spawnSyncCallCount += 1;
                // First call: version check (installed). Second call: `ollama list` (model missing).
                if (spawnSyncCallCount === 1) return { status: 0, stdout: '', error: null };
                return { status: 0, stdout: 'NAME\n(empty)', error: null };
            },
            spawnFn: fakeSpawn({ exitCode: 0, stdoutLines: ['pulling manifest\n', '100%\n'] }),
            log: (msg) => logs.push(msg),
            modelName: 'qwen3:8b',
        });
        assert.strictEqual(status.ollamaInstalled, true);
        assert.strictEqual(status.modelPulled, true);
        assert.ok(logs.some((l) => l.includes('Pulling qwen3:8b')));
    });

    await test('ensureOllamaAndModel records an honest manual fallback when the model pull fails', async () => {
        let spawnSyncCallCount = 0;
        const status = await ensureOllamaAndModel({
            spawnSyncFn: () => {
                spawnSyncCallCount += 1;
                if (spawnSyncCallCount === 1) return { status: 0, stdout: '', error: null };
                return { status: 0, stdout: 'NAME\n(empty)', error: null };
            },
            spawnFn: fakeSpawn({ exitCode: 1, stdoutLines: [] }),
            log: () => {},
            modelName: 'qwen3:8b',
        });
        assert.strictEqual(status.modelPulled, false);
        assert.ok(status.manualStepsNeeded.some((s) => s.includes('ollama pull qwen3:8b')));
    });

    // FOUND LIVE 2026-12-12 (laptop): a failed/never-completed pull left zero diagnostic trail -
    // just an empty `ollama list` and no record of what `ollama pull` itself had actually said.
    // This confirms the manual-fallback message now carries that context.
    await test('ensureOllamaAndModel\'s manual fallback for a failed pull includes the last real status line it saw', async () => {
        let spawnSyncCallCount = 0;
        const status = await ensureOllamaAndModel({
            spawnSyncFn: () => {
                spawnSyncCallCount += 1;
                if (spawnSyncCallCount === 1) return { status: 0, stdout: '', error: null };
                return { status: 0, stdout: 'NAME\n(empty)', error: null };
            },
            spawnFn: fakeSpawn({ exitCode: 1, stdoutLines: ['pulling manifest\n', 'Error: connection refused\n'] }),
            log: () => {},
            modelName: 'qwen3:8b',
        });
        assert.strictEqual(status.modelPulled, false);
        assert.ok(status.manualStepsNeeded.some((s) => s.includes('Error: connection refused')),
            'should surface the actual last ollama pull output, not just a generic "run it yourself"');
    });

    await test('ensureOllamaAndModel\'s manual fallback for a failed pull with zero output says so explicitly', async () => {
        let spawnSyncCallCount = 0;
        const status = await ensureOllamaAndModel({
            spawnSyncFn: () => {
                spawnSyncCallCount += 1;
                if (spawnSyncCallCount === 1) return { status: 0, stdout: '', error: null };
                return { status: 0, stdout: 'NAME\n(empty)', error: null };
            },
            spawnFn: fakeSpawn({ exitCode: 1, stdoutLines: [] }),
            log: () => {},
            modelName: 'qwen3:8b',
        });
        assert.ok(status.manualStepsNeeded.some((s) => s.includes('no output was captured at all')),
            'zero output is itself a useful diagnostic (process killed/never started), not something to hide');
    });

    await test('ensureOllamaAndModel records an honest manual fallback when the installer download itself fails', async () => {
        const status = await ensureOllamaAndModel({
            spawnSyncFn: fakeSpawnSync({ error: new Error('ENOENT') }), // not installed
            httpsGetFn: (url, callback) => {
                const request = new EventEmitter();
                setImmediate(() => request.emit('error', new Error('network unreachable')));
                return request;
            },
            log: () => {},
        });
        assert.strictEqual(status.ollamaInstalled, false);
        assert.strictEqual(status.manualStepsNeeded.length, 1);
        assert.ok(status.manualStepsNeeded[0].includes('ollama.com/download/windows'));
    });

    await test('ensureOllamaAndModel records an honest manual fallback when the silent install does not confirm success', async () => {
        let spawnSyncCallCount = 0;
        const status = await ensureOllamaAndModel({
            spawnSyncFn: () => {
                spawnSyncCallCount += 1;
                if (spawnSyncCallCount === 1) return { status: null, error: new Error('ENOENT') }; // not installed yet
                if (spawnSyncCallCount === 2) return { status: 1, error: null }; // installer run, bad exit code
                return { status: null, error: new Error('ENOENT') }; // post-install re-check still fails
            },
            httpsGetFn: fakeHttpsGet({ statusCode: 200, headers: {} }),
            log: () => {},
        });
        assert.strictEqual(status.ollamaInstalled, false);
        assert.ok(status.manualStepsNeeded.some((s) => s.includes('Run the downloaded installer')));
    });

    // `ollama pull`
    // redraws its progress in place with `\r` rather than printing a new line per update - forwarding
    // every raw chunk flooded the terminal with thousands of lines. This confirms the fix: only one
    // log per new 10% step, never a raw duplicate-percent chunk.
    await test('REGRESSION (2026-12-15): pullModel logs each 10% step once, not every raw redrawn-progress chunk', async () => {
        const logged = [];
        const spawnFn = fakeSpawn({
            exitCode: 0,
            stdoutLines: ['pulling manifest\n', '5%\r', '5%\r', '5%\r', '12%\r', '20%\r', '20%\r', '100%\r', 'success\n'],
        });
        const ok = await pullModel('qwen2.5:1.5b', spawnFn, (line) => logged.push(line));
        assert.strictEqual(ok, true);
        const percentLogs = logged.filter((l) => /^\d+%$/.test(l));
        assert.deepStrictEqual(percentLogs, ['20%', '100%'], 'only real new 10%-step values should be logged, duplicates and the 5%/12% non-steps suppressed');
        assert.ok(logged.includes('pulling manifest'), 'non-percentage status lines still get through as-is');
        assert.ok(logged.includes('success'));
    });

    console.log(`\n${passed} test(s) passed.`);
    if (process.exitCode) console.error('\nSOME TESTS FAILED.');
    process.exit(process.exitCode || 0);
}

main();
