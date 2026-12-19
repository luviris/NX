"""Launch the macOS local fixture and sample RSS in KiB. No browsing data."""
from pathlib import Path
import subprocess
import sys
import time

def content():
    rows = subprocess.check_output(["ps","-axo","pid=,rss=,comm="],text=True).splitlines()
    return {int(row[0]):int(row[1]) for line in rows if len(row:=line.split(None,2))==3
            and row[2].endswith("com.apple.WebKit.WebContent")}

def run(script, directory, seconds):
    if int(seconds) < 0:
        raise ValueError('duration cannot be negative')
    output=Path(directory)
    output.mkdir(parents=True, exist_ok=False)
    previous=set(content())
    process=subprocess.Popen(["build/rounds/ReadingBenchmark",script,directory,seconds])
    child=None
    start=time.monotonic()
    try:
        with (output/"rss.csv").open("w") as f:
            f.write("elapsed,hostKiB,contentKiB\n")
            while process.poll() is None:
                elapsed=time.monotonic()-start
                if elapsed>int(seconds)+150:
                    raise TimeoutError("WebKit did not finish")
                current=content()
                if child is None and elapsed<3:
                    added=set(current)-previous
                    if len(added)==1:
                        child=added.pop()
                host=subprocess.run(["ps","-p",str(process.pid),"-o","rss="],capture_output=True,text=True).stdout.strip()
                if host and (output/"progress.json").exists():
                    f.write(f"{elapsed:.2f},{host},{current.get(child,'')}\n")
                    f.flush()
                time.sleep(1)
        sys.exit(process.returncode)
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait()

if __name__ == "__main__":
    run(*sys.argv[1:])
