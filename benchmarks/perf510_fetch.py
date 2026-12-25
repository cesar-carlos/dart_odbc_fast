"""Alternate two AOT clients at each query so both use the same SQL Server load."""
import json
import os
import subprocess
import sys
from contextlib import ExitStack


def start(stack, executable, library):
    env = dict(os.environ, ODBC_FAST_NATIVE_LIBRARY=library)
    command = [executable, '--paired']
    if 'ODBC_BENCH_CONTAINER' in env:
        command = ['docker', 'exec', '-i', '-e', 'ODBC_FAST_NATIVE_LIBRARY',
                   '-e', 'ODBC_TEST_DSN', env['ODBC_BENCH_CONTAINER']] + command
    return stack.enter_context(subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env))


def paired(stack, reverse):
    clients = [start(stack, *sys.argv[1:3]), start(stack, *sys.argv[3:5])]
    try:
        lines = [client.stdout.readline() for client in clients]
        i = int(reverse)
        while lines[0].strip() == 'ready':
            if lines[0] != lines[1]:
                raise RuntimeError('Clients out of sync')
            for j in [i % 2, 1 - i % 2]:
                client = clients[j]
                client.stdin.write('go\n')
                client.stdin.flush()
                lines[j] = client.stdout.readline()
            i += 1
        results = [json.loads(line) for line in lines]
        if results[0].keys() != results[1].keys():
            raise RuntimeError('Mismatched cases')
        if any(client.wait() for client in clients):
            raise RuntimeError('Client failed')
        print(json.dumps(results))
    finally:
        for client in clients:
            if client.poll() is None:
                client.stdin.close()


with ExitStack() as stack:
    paired(stack, '--reverse' in sys.argv)
