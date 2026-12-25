#!/usr/bin/env python3
import argparse
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import threading

SUMMARY = re.compile(r"^(\d+) tests, (\d+) failed$", re.M)
FAILED = re.compile(r"^\s*FAIL\s+(\S+)", re.M)


def run(command, folder, seconds):
    try:
        done = subprocess.run(command, cwd=folder, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=seconds, text=True, errors="replace")
        return done.returncode, done.stdout
    except subprocess.TimeoutExpired as late:
        return None, (late.stdout or b"").decode(errors="replace") if isinstance(late.stdout, bytes) else (late.stdout or "")


def make(folder, checks):
    return run(["make", "-s", "-f", "tests/linux/Makefile", "OUT=build/mutations", *checks], folder, 900)


def test(folder, name, seconds):
    return run(["build/mutations/core_tests", name], folder, seconds)


def judge(folder, case, checks, seconds):
    path = os.path.join(folder, case["file"])
    with open(path, encoding="utf-8", newline="") as file:
        original = file.read()
    if original.count(case["find"]) != 1:
        return "NOT RUN", "the text to change is not there exactly once"
    try:
        with open(path, "w", encoding="utf-8", newline="") as file:
            file.write(original.replace(case["find"], case["replace"]))
        code, output = make(folder, checks)
        if code != 0:
            return "DID NOT BUILD", "\n".join(line for line in output.splitlines() if "error" in line)[:600]
        code, output = test(folder, case["filter"], seconds)
        if code is None:
            return "CAUGHT", f"still running after {seconds} s"
        failed = [name for name in FAILED.findall(output) if case["filter"] in name]
        if failed:
            return "CAUGHT", ", ".join(failed[:4])
        if code != 0:
            return "CAUGHT", f"ended with {code}"
        return "MISSED", output.strip().splitlines()[-1] if output.strip() else ""
    finally:
        with open(path, "w", encoding="utf-8", newline="") as file:
            file.write(original)


def main():
    options = argparse.ArgumentParser()
    options.add_argument("-j", type=int, default=4)
    options.add_argument("--seconds", type=int, default=120)
    options.add_argument("--checked", action="store_true")
    options.add_argument("names", nargs="*")
    wanted = options.parse_args()
    root = os.getcwd()
    checks = [] if wanted.checked else ["CHECKS=-O0 -g0"]
    with open("tests/mutations.json", encoding="utf-8") as file:
        cases = [case for case in json.load(file) if case["suite"] == "core"]
    if wanted.names:
        cases = [case for case in cases if any(name in case["name"] or name in case["filter"] for name in wanted.names)]
    if not cases:
        print("NOT RUN: no case matches")
        return 3
    code, output = make(root, checks)
    if code != 0:
        print(output[-3000:])
        print("BASELINE FAILED: the unchanged sources did not build")
        return 3
    broken = {}
    for name in sorted({case["filter"] for case in cases}):
        code, output = test(root, name, wanted.seconds)
        summary = SUMMARY.search(output)
        if code != 0 or not summary or summary.group(1) == "0":
            broken[name] = "matches no test" if summary and summary.group(1) == "0" else "fails on the unchanged sources"
            print(f"BASELINE FAIL [{name}] {broken[name]}")
    waiting = queue.Queue()
    for case in cases:
        if case["filter"] not in broken:
            waiting.put(case)
    results = []
    lock = threading.Lock()

    def work(number):
        folder = os.path.join(root, "build", f"mutant-{number}")
        shutil.rmtree(folder, ignore_errors=True)
        os.makedirs(os.path.join(folder, "build"))
        for part in ("src", "tests"):
            shutil.copytree(os.path.join(root, part), os.path.join(folder, part))
        shutil.copytree(os.path.join(root, "build", "mutations"), os.path.join(folder, "build", "mutations"))
        while True:
            try:
                case = waiting.get_nowait()
            except queue.Empty:
                break
            outcome, detail = judge(folder, case, checks, wanted.seconds)
            with lock:
                results.append(outcome)
                print(f"{outcome:<14} {case['name']}  [{case['filter']}] {detail}", flush=True)
        shutil.rmtree(folder, ignore_errors=True)

    workers = [threading.Thread(target=work, args=(number,)) for number in range(min(wanted.j, len(cases)))]
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
    caught = results.count("CAUGHT")
    print(f"{len(cases)} cases, {caught} caught, {len(cases) - caught} not")
    return 0 if caught == len(cases) else 1


if __name__ == "__main__":
    sys.exit(main())
