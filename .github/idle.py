"""Records when each process of a check runs, waits, faults and is in the kernel. Run as root on Linux."""
import gzip, json, os, pathlib, pwd, shutil, statistics, subprocess, sys, time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "docs/speed"))
import bench

T = pathlib.Path("/sys/kernel/tracing")
KERNEL = """do_exit exit_mmap dup_mm copy_page_range do_madvise madvise_collapse collapse_file hpage_collapse_scan_file
do_huge_pmd_anonymous_page do_anonymous_page do_wp_page do_cow_fault do_fault shmem_fault shmem_alloc_and_add_folio
handle_mm_fault folio_zero_user clear_huge_page unmap_vmas unmap_region zap_page_range_single vfs_statx do_sys_openat2
vfs_read filemap_fault do_readlinkat pipe_read pipe_write do_poll mmput shmem_undo_range __do_sys_mincore lru_add_drain_all
do_mmap __fput schedule kernel_clone load_elf_binary begin_new_exec""".split()


def put(name, text):
    try:
        (T / name).write_text(str(text))
        return True
    except OSError as e:
        print("cannot set", name, text, e)
        return False


def main():
    root, out = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve()
    tools = dict(item.split("=", 1) for item in sys.argv[3:])
    out.mkdir(parents=True, exist_ok=True)
    user = pwd.getpwnam(os.environ["SUDO_USER"])
    rows = []

    def run(tool, project):
        command = tools[tool].split() + ["-p", bench.CONFIG, "--noEmit", "--incremental", "false", "--composite", "false", "--pretty", "false"]
        before = os.times()
        start = time.clock_gettime_ns(time.CLOCK_MONOTONIC)
        r = subprocess.run(command, cwd=root / project, user=user.pw_uid, group=user.pw_gid, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        end = time.clock_gettime_ns(time.CLOCK_MONOTONIC)
        after = os.times()
        time.sleep(0.03) # a program can leave the freeing of its memory to others
        return dict(tool=tool, project=project, exit=r.returncode, start=start, end=end, user=after.children_user - before.children_user, system=after.children_system - before.children_system)

    put("tracing_on", 0)
    put("current_tracer", "nop")
    put("trace_clock", "mono")
    put("buffer_size_kb", 60000)
    groups = dict(sched=["sched/sched_switch", "sched/sched_process_fork", "sched/sched_process_exit", "sched/sched_process_exec"],
                  kernel=["raw_syscalls/sys_enter", "raw_syscalls/sys_exit", "exceptions/page_fault_user"])
    rounds = int(os.environ.get("ROUNDS", 15))
    with bench.temporary_configs(root, bench.PROJECTS):
        # Wall time with nothing recorded. The order of the tools changes each round, and the first round is a warm-up.
        names = list(tools)
        for project in bench.PROJECTS:
            times = {name: [] for name in names}
            for i in range(rounds + 1):
                turn = i % len(names)
                for name in names[turn:] + names[:turn]:
                    row = run(name, project) | {"kind": "wall", "round": i}
                    rows.append(row)
                    if i:
                        times[name].append((row["end"] - row["start"]) / 1e6)
            print(project, "  ".join(f"{name} {statistics.median(t):.1f} (min {min(t):.1f})" for name, t in times.items()), flush=True)
        for project in bench.PROJECTS:
            for tool in tools:
                run(tool, project)
                for kind in ("plain", "sched", "sched", "kernel"):
                    if kind == "kernel" and tool == "tsc-rs":
                        continue
                    on = [] if kind == "plain" else groups["sched"] + (groups["kernel"] if kind == "kernel" else [])
                    for event in on:
                        put(f"events/{event}/enable", 1)
                    put("trace", "")
                    put("tracing_on", 1 if on else 0)
                    row = run(tool, project) | {"kind": kind}
                    put("tracing_on", 0)
                    for event in on:
                        put(f"events/{event}/enable", 0)
                    if on:
                        row["file"] = f"{len(rows)}-{tool}-{project.replace('/', '-')}-{kind}.gz"
                        with open(T / "trace", "rb") as source, gzip.open(out / row["file"], "wb", 3) as target:
                            shutil.copyfileobj(source, target, 1 << 20)
                    rows.append(row)
                    print(tool, project, kind, row["exit"], round((row["end"] - row["start"]) / 1e6, 1), "ms cpu", round(row["user"] * 1e3), round(row["system"] * 1e3), flush=True)
        # Time in some functions of the kernel, which include what they call.
        known = {line.split()[0] for line in (T / "available_filter_functions").read_text().splitlines()}
        put("set_ftrace_filter", "\n".join(f for f in KERNEL if f in known) + "\n")
        for project in bench.PROJECTS:
            for tool in tools:
                put("function_profile_enabled", 0)
                put("function_profile_enabled", 1)
                row = run(tool, project) | {"kind": "functions"}
                put("function_profile_enabled", 0)
                total = {}
                for path in (T / "trace_stat").glob("function*"):
                    for line in path.read_text().splitlines()[2:]:
                        parts = line.split()
                        if len(parts) >= 4 and parts[3] == "us":
                            old = total.get(parts[0], (0, 0.0))
                            total[parts[0]] = old[0] + int(parts[1]), old[1] + float(parts[2])
                row["functions"] = total
                rows.append(row)
    (out / "rows.json").write_text(json.dumps(rows))


main()
