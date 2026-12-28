"""Windows desktop entry point for MetalRTX Studio."""

from collections.abc import Callable
import os
from pathlib import Path
from queue import Empty, Queue
import subprocess
import sys
from threading import Thread
import tkinter as tk
from tkinter import filedialog, ttk

if not __package__ and not getattr(sys, "frozen", False):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from studio.converter.msl_compiler import detect_toolchain
from studio.converter.pipeline import convert_pack
from studio.converter.preprocessor import load_pack_contents
from studio.converter.properties_parser import _canonical_profile_name, parse_properties_file
from studio.studio_update import check_for_update, download_and_restart

try:
    from studio._build_info import BUILD_SHA
except ModuleNotFoundError:
    BUILD_SHA = "development"


class StudioWindow:
    def __init__(self, root: tk.Tk):
        self.root = root
        self.events = Queue()
        self.busy = False
        self.source = None
        self.last_output = None
        self.output = tk.StringVar(value=str(Path.home() / "Downloads"))
        self.profile = tk.StringVar(value="Default")
        self.input_text = tk.StringVar()
        self.status = tk.StringVar(value="Choose a Java shader pack to begin.")

        root.title("MetalRTX Studio")
        root.geometry("760x580")
        root.minsize(620, 500)
        root.configure(background="#10141c")
        style = ttk.Style(root)
        style.theme_use("clam")
        style.configure(".", font=("Segoe UI", 10), background="#10141c", foreground="#edf0f6")
        style.configure("Title.TLabel", font=("Segoe UI", 22, "bold"))
        style.configure("Muted.TLabel", foreground="#a8b5ca")
        style.configure("TButton", padding=(12, 7), background="#263247", bordercolor="#34445d")
        style.map("TButton", background=[("active", "#344766")], foreground=[("disabled", "#8a97ad")])
        style.configure("Accent.TButton", background="#13518f", foreground="white")
        style.map("Accent.TButton", background=[("active", "#1d65aa"), ("disabled", "#263247")])
        style.configure("TEntry", fieldbackground="#1a2230", insertcolor="#edf0f6")
        style.map("TEntry", fieldbackground=[("readonly", "#1a2230")])
        style.configure("TCombobox", arrowcolor="#edf0f6")
        style.map("TCombobox", fieldbackground=[("readonly", "#1a2230"), ("disabled", "#1a2230")])
        style.configure("Horizontal.TProgressbar", background="#48a2ff", troughcolor="#263247")
        root.option_add("*TCombobox*Listbox.background", "#1a2230")
        root.option_add("*TCombobox*Listbox.foreground", "#edf0f6")

        panel = ttk.Frame(root, padding=24)
        panel.pack(fill="both", expand=True)
        panel.columnconfigure(0, weight=1)
        panel.rowconfigure(7, weight=1)
        ttk.Label(panel, text="MetalRTX Studio", style="Title.TLabel").grid(sticky="w")
        ttk.Label(panel, text="Convert Java shader packs for MetalRTX on iOS.", style="Muted.TLabel").grid(
            sticky="w", pady=(2, 14)
        )

        self.banner = ttk.Frame(panel)
        self.banner.grid(row=2, sticky="ew", pady=(0, 12))
        self.update_label = ttk.Label(self.banner)
        self.update_label.pack(side="left")
        self.update_button = ttk.Button(self.banner, text="Update & Restart", style="Accent.TButton")
        self.update_button.pack(side="right")
        self.banner.grid_remove()

        inputs = ttk.Frame(panel)
        inputs.grid(row=3, sticky="ew")
        inputs.columnconfigure(1, weight=1)
        ttk.Label(inputs, text="Shader pack").grid(row=0, column=0, sticky="w", padx=(0, 12))
        ttk.Entry(inputs, textvariable=self.input_text, state="readonly").grid(row=0, column=1, sticky="ew")
        self.zip_button = ttk.Button(inputs, text="Browse ZIP", command=self.browse_zip)
        self.zip_button.grid(row=0, column=2, padx=(8, 0))
        self.folder_button = ttk.Button(inputs, text="Browse Folder", command=self.browse_folder)
        self.folder_button.grid(row=0, column=3, padx=(8, 0))
        ttk.Label(inputs, text="Output folder").grid(row=1, column=0, sticky="w")
        self.output_entry = ttk.Entry(inputs, textvariable=self.output)
        self.output_entry.grid(row=1, column=1, sticky="ew", pady=8)
        self.output_button = ttk.Button(inputs, text="Browse Folder", command=self.browse_output)
        self.output_button.grid(row=1, column=3, padx=(8, 0))
        ttk.Label(inputs, text="Profile defaults").grid(row=2, column=0, sticky="w")
        self.profiles = ttk.Combobox(inputs, textvariable=self.profile, values=("Default",), state="readonly")
        self.profiles.grid(row=2, column=1, sticky="w")

        actions = ttk.Frame(panel)
        actions.grid(row=4, sticky="ew", pady=(16, 10))
        self.convert_button = ttk.Button(actions, text="Convert Pack", style="Accent.TButton", command=self.convert)
        self.convert_button.pack(side="left")
        self.open_button = ttk.Button(actions, text="Open Output Folder", command=self.open_output)
        self.open_button.pack(side="right")
        self.bar = ttk.Progressbar(panel, mode="determinate")
        self.bar.grid(row=5, sticky="ew")
        ttk.Label(panel, textvariable=self.status, style="Muted.TLabel").grid(row=6, sticky="w", pady=8)

        console = ttk.Frame(panel)
        console.grid(row=7, sticky="nsew")
        scroll = ttk.Scrollbar(console)
        scroll.pack(side="right", fill="y")
        self.log = tk.Text(
            console, state="disabled", wrap="word", relief="flat", background="#171e2a",
            foreground="#dce6f5", font=("Consolas", 10), padx=10, pady=8, height=8,
            yscrollcommand=scroll.set,
        )
        self.log.pack(fill="both", expand=True)
        scroll.configure(command=self.log.yview)

        self.set_busy(False)
        root.protocol("WM_DELETE_WINDOW", self.close)
        root.after(40, self.poll_events)
        if os.name == "nt" and getattr(sys, "frozen", False):
            Thread(target=self.check_update, daemon=True).start()

    def set_busy(self, busy):
        self.busy = busy
        state = "disabled" if busy else "normal"
        for control in (self.zip_button, self.folder_button, self.output_entry,
                        self.output_button, self.update_button):
            control.configure(state=state)
        self.profiles.configure(state="disabled" if busy else "readonly")
        self.convert_button.configure(state="normal" if self.source and not busy else "disabled")
        self.open_button.configure(state="normal" if self.last_output and not busy else "disabled")

    def close(self):
        if not self.busy:
            self.root.destroy()

    def append_log(self, message):
        self.log.configure(state="normal")
        self.log.insert("end", message + "\n")
        self.log.see("end")
        self.log.configure(state="disabled")

    def poll_events(self):
        try:
            while True:
                callback, args = self.events.get_nowait()
                callback(*args)
        except Empty:
            self.root.after(40, self.poll_events)

    def post(self, callback, *args):
        self.events.put((callback, args))

    def run_task(self, work: Callable, on_success: Callable):
        self.set_busy(True)

        def worker():
            try:
                result = work()
            except Exception as exc:
                self.post(self.task_failed, str(exc))
            else:
                self.post(self.task_finished, on_success, result)

        Thread(target=worker, daemon=True).start()

    def task_failed(self, message):
        self.status.set("Operation failed.")
        self.append_log(message)
        self.set_busy(False)

    def task_finished(self, callback, result):
        self.set_busy(False)
        callback(result)

    def browse_zip(self):
        path = filedialog.askopenfilename(filetypes=[("Java shader ZIP", "*.zip")], parent=self.root)
        if path:
            self.select_pack(Path(path))

    def browse_folder(self):
        path = filedialog.askdirectory(parent=self.root)
        if path:
            self.select_pack(Path(path))

    def browse_output(self):
        path = filedialog.askdirectory(parent=self.root)
        if path:
            self.output.set(path)

    def select_pack(self, path):
        self.source = None
        self.last_output = None
        self.input_text.set(str(path))
        self.profile.set("Default")
        self.profiles.configure(values=("Default",))
        self.output.set(str(path.parent if path.suffix.lower() == ".zip" and path.is_file()
                            else Path.home() / "Downloads"))
        self.bar.configure(value=0)
        self.status.set("Inspecting shader pack…")

        def read_profiles():
            contents = load_pack_contents(path, include_geometry=True)
            raw_profiles = parse_properties_file(contents.properties_text)[1]
            return tuple(dict.fromkeys(_canonical_profile_name(name) for name in raw_profiles))

        def show_profiles(names):
            self.source = path
            # A pack can define a profile literally named Default.
            self.profiles.configure(values=("Default", *(f"{name} (pack profile)" if name == "Default"
                                                         else name for name in names)))
            self.status.set("Ready to convert.")
            self.set_busy(False)

        self.run_task(read_profiles, show_profiles)

    def convert(self):
        output = self.output.get().strip()
        if not output:
            self.status.set("Choose an output folder.")
            return
        selected = self.profile.get()
        profile = {"Default": None, "Default (pack profile)": "Default"}.get(selected, selected)
        source = self.source
        self.last_output = None
        self.bar.configure(value=0)
        self.status.set("Preparing conversion…")
        self.append_log(f"Converting {source.name} · {selected}")

        def work():
            if not detect_toolchain().can_compile:
                raise RuntimeError("Conversion requires glslangValidator.exe and spirv-cross.exe.")
            return convert_pack(
                source, output, runtime_target="universal", make_zip=True, profile=profile,
                progress=lambda *args: self.post(self.show_progress, *args),
            )

        self.run_task(work, self.show_result)

    def show_progress(self, message, completed, total):
        self.bar.configure(value=100 * completed / total)
        self.status.set(message)
        self.append_log(message)

    def show_result(self, result):
        self.last_output = Path(result.output_dir).parent
        self.bar.configure(value=100)
        self.status.set("Conversion complete." if result.success else "Conversion finished with errors.")
        for report in result.report["passes"]:
            detail = report.get("error") or report.get("reason")
            if detail:
                self.append_log(f'{report["name"]}: {detail}')
        self.append_log(f'{result.report["status"]} · {result.zip_path or result.output_dir}')
        self.append_log(f"Report: {Path(result.output_dir) / 'conversion_report.json'}")
        self.set_busy(False)

    def open_output(self):
        try:
            os.startfile(self.last_output)
        except OSError as exc:
            self.append_log(str(exc))

    def check_update(self):
        update = check_for_update(BUILD_SHA)
        if update:
            self.post(self.show_update, update)

    def show_update(self, update):
        self.update_label.configure(text=f"Studio update available · {update.sha}")
        self.update_button.configure(command=lambda: self.install_update(update))
        self.banner.grid()

    def install_update(self, update):
        self.status.set("Downloading Studio update…")
        self.run_task(lambda: download_and_restart(update), lambda _: self.root.destroy())


def main():
    if sys.argv[1:] == ["--smoke-test"]:
        tk.Tcl()
        tools = detect_toolchain()
        if not tools.can_compile:
            return 1
        for binary, flag in ((tools.glslang_path, "--version"), (tools.spirv_cross_path, "--revision")):
            if subprocess.run([binary, flag], capture_output=True, timeout=10).returncode:
                return 1
        return 0
    root = tk.Tk()
    StudioWindow(root)
    root.mainloop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
