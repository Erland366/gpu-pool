"""gpu-pool's commands: thin launchers for the bash tools shipped in this package.

    gpu-pool ...   the job queue (pool.sh). Its queue lives in $GPU_POOL_HOME (default ~/.gpu-pool), shared by every
                   project; a job runs in the folder it was submitted from. POOL_DIR overrides the queue folder.
    gpu-run ...    run a command in one of the current project's images (run.sh)
    gpu-build ...  build the current project's images (build.sh)
"""
import os
import sys
from importlib.metadata import PackageNotFoundError, version

try:
    __version__ = version("gpu-pool")
except PackageNotFoundError:  # running from a source checkout
    __version__ = "unknown"

_HERE = os.path.dirname(os.path.abspath(__file__))


def _exec(script, env_extra=None):
    env = dict(os.environ)
    env["GPU_POOL_VERSION"] = __version__
    env.update(env_extra or {})
    os.execvpe("bash", ["bash", os.path.join(_HERE, script), *sys.argv[1:]], env)


def pool():
    env = {"GPU_POOL_NAME": "gpu-pool"}
    if not os.environ.get("POOL_DIR"):
        home = os.environ.get("GPU_POOL_HOME") or os.path.join(os.path.expanduser("~"), ".gpu-pool")
        env["POOL_DIR"] = os.path.abspath(home)
    _exec("pool.sh", env)


def run():
    _exec("run.sh", {"GPU_POOL_NAME": "gpu-run"})


def build():
    _exec("build.sh", {"GPU_POOL_NAME": "gpu-build"})
