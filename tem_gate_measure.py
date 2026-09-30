"""TEM ring width and ring-to-groove vertical measurement. Run: python tem_gate_measure.py"""
from __future__ import annotations

import csv
import math
from dataclasses import dataclass
from pathlib import Path
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageOps, ImageTk
#AAAAAAAAAA
#BBBBBBB
#CCCCCC
@dataclass
class Measurement:
    roi: tuple[int, int, int, int]  # left, top, right-exclusive, bottom-exclusive
    left: float
    right: float
    source: str
    contour: np.ndarray | None = None
    number: int = 0

    @property
    def width(self):
        return self.right - self.left

    @property
    def y(self):
        return (self.roi[1] + self.roi[3] - 1) / 2

    @property
    def distance(self):
        return self.width

    @property
    def kind(self):
        return "horizontal_width"


@dataclass
class VerticalMeasurement:
    reference_roi: tuple[int, int, int, int]
    groove_roi: tuple[int, int, int, int] | None = None
    reference_y: float | None = None
    groove_y: float | None = None
    reference_source: str = "unresolved"
    groove_source: str = "unresolved"
    reference_contour: np.ndarray | None = None
    groove_contour: np.ndarray | None = None
    number: int = 0

    @property
    def complete(self):
        return (self.groove_roi is not None and self.reference_y is not None
                and self.groove_y is not None
                and self.reference_source != "unresolved" and self.groove_source != "unresolved")

    @property
    def distance(self):
        return abs(self.groove_y - self.reference_y) if self.complete else None

    @property
    def kind(self):
        return "vertical_distance"

    @property
    def source(self):
        if not self.complete:
            return "unresolved"
        sources = (self.reference_source, self.groove_source)
        if sources == ("auto", "auto"):
            return "auto"
        return "manual" if sources == ("manual", "manual") else "manual_corrected"


@dataclass
class GrooveDetection:
    y: float
    contour: np.ndarray


def valid_roi(image, roi):
    x0, y0, x1, y1 = roi
    w, h = image.size
    return (0 <= x0 < x1 <= w and 0 <= y0 < y1 <= h
            and min(x1-x0, y1-y0) >= 7)


def read_image(path):
    with Image.open(path) as img:
        if getattr(img, "n_frames", 1) != 1:
            raise ValueError("不支援多頁影像，請先另存需要量測的單張圖片。")
        img = ImageOps.exif_transpose(img)
        if img.mode.startswith("I") or img.mode == "F":
            arr = np.asarray(img, dtype=np.float64)
            if not np.isfinite(arr).all():
                raise ValueError("圖片包含非有限像素值。")
            low, high = arr.min(), arr.max()
            arr = (arr - low) * (255 / (high - low)) if high > low else np.zeros_like(arr)
            return Image.fromarray(arr.astype(np.uint8)).convert("RGB")
        return img.convert("RGB")


def detect_ring(image, roi, *, fallback=False):
    """Keep the original width detector; opt into fallback passes for vertical use."""
    x0, y0, x1, y1 = roi
    if not valid_roi(image, roi):
        return None
    gray = cv2.cvtColor(np.asarray(image.crop(roi)), cv2.COLOR_RGB2GRAY)
    if int(gray.max()) - int(gray.min()) < 5:
        return None
    gray = cv2.GaussianBlur(gray, (3, 3), 0)
    enhanced = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(4, 4)).apply(gray)
    passes = [(enhanced, True)]
    if fallback:
        passes.extend([(enhanced, False), (gray, False)])
    for pixels, close in passes:
        _, mask = cv2.threshold(pixels, 0, 255, cv2.THRESH_BINARY_INV | cv2.THRESH_OTSU)
        if close:
            mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8))
        contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        rh, rw = mask.shape
        candidates = []
        for contour in contours:
            x, y, cw, ch = cv2.boundingRect(contour)
            if x <= 0 or y <= 0 or x+cw >= rw or y+ch >= rh:
                continue
            if cv2.contourArea(contour) < 8:
                continue
            if cv2.pointPolygonTest(contour, ((rw-1)/2, (rh-1)/2), False) >= 0:
                candidates.append(contour)
        if candidates:
            contour = max(candidates, key=cv2.contourArea).reshape(-1, 2) + (x0, y0)
            return Measurement(roi, float(contour[:, 0].min()), float(contour[:, 0].max()), "auto", contour)
    return None


def detect_groove(image, roi):
    """Find B: the dark-to-bright end of a top-connected groove, not the lower U line."""
    if not valid_roi(image, roi):
        return None
    x0, y0, _, _ = roi
    gray = cv2.cvtColor(np.asarray(image.crop(roi)), cv2.COLOR_RGB2GRAY)
    gray = cv2.GaussianBlur(gray, (3, 3), 0)
    if np.percentile(gray, 90) - np.percentile(gray, 10) < 15:
        return None
    _, mask = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY_INV | cv2.THRESH_OTSU)
    _, labels, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
    h, w = gray.shape
    # The user centers the black groove and includes its shaft at the ROI top.
    central_top = labels[0, w//3:w-w//3]
    ids = [int(i) for i in np.unique(central_top) if i != 0 and stats[i, cv2.CC_STAT_AREA] >= 8]
    if len(ids) != 1:
        return None
    component = labels == ids[0]
    if component[-1].any():
        return None  # Groove is truncated, or joined to a different structure.
    top_x = np.where(component[:max(2, h//4)])[1]
    if len(top_x) < 3:
        return None
    left = int(np.floor(np.percentile(top_x, 25)))
    right = int(np.ceil(np.percentile(top_x, 75))) + 1
    if right-left < 3:
        return None
    coverage = component[:, left:right].mean(axis=1)
    if coverage[0] < 0.5:
        return None
    exits = [i for i in range(2, h-2) if np.all(coverage[i:i+2] < 0.5)]
    if not exits:
        return None
    exit_y = exits[0]
    profile = gray[:, left:right].mean(axis=1).astype(np.float32)
    profile = cv2.GaussianBlur(profile[:, None], (1, 5), 0).ravel()
    gradient = np.gradient(profile)
    # Search through the first exit from the top-connected dark component.
    # Include early transitions in blurred edges; stop before lower detached lines.
    radius = max(3, min(6, h//8))
    start, stop = 2, min(h-2, exit_y+radius+1)
    if start >= stop:
        return None
    peak = start + int(np.argmax(gradient[start:stop]))
    competing = [i for i in range(start, stop)
                 if abs(i-peak) >= 6 and gradient[i] >= 0.85*gradient[peak]
                 and gradient[i] >= gradient[i-1] and gradient[i] > gradient[i+1]]
    if competing:
        return None  # Two plausible transitions: ask the user to refine the ROI.
    before = gray[max(0, peak-3):peak, left:right].mean(axis=0)
    after = gray[peak+1:min(h, peak+4), left:right].mean(axis=0)
    if (gradient[peak] < 3 or float(np.mean(after-before)) < 15
            or np.mean(after-before >= 10) < 0.6):
        return None
    contours, _ = cv2.findContours(component.astype(np.uint8), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    contour = max(contours, key=cv2.contourArea).reshape(-1, 2) + (x0, y0)
    return GrooveDetection(float(y0+peak), contour)


def parse_scale(value):
    if not value.strip():
        return None
    try:
        scale = float(value)
    except ValueError:
        raise ValueError("nm/pixel 必須為大於零的有限數字，或留白。") from None
    if not math.isfinite(scale) or scale <= 0:
        raise ValueError("nm/pixel 必須為大於零的有限數字，或留白。")
    return scale


def label_for(m, scale=None):
    direction = "V" if isinstance(m, VerticalMeasurement) else "H"
    prefix = f"#{m.number} " if m.number else ""
    label = f"{prefix}{direction} {m.distance:.2f} px"
    if scale is not None:
        label += f" / {m.distance*scale:.2f} nm"
    return label


def vertical_geometry(m):
    """Shared image-coordinate geometry for the canvas and full-resolution export."""
    arrow_x = None
    if m.complete:
        arrow_x = (m.reference_roi[0]+m.reference_roi[2]-1
                   +m.groove_roi[0]+m.groove_roi[2]-1)/4
    lines = []
    for name in ("reference", "groove"):
        roi, y = getattr(m, name+"_roi"), getattr(m, name+"_y")
        if roi is not None and y is not None:
            left, right = roi[0], roi[2]-1
            if arrow_x is not None:
                left, right = min(left, arrow_x), max(right, arrow_x)
            lines.append((left, y, right, y))
    return lines, arrow_x


def annotated_image(image, measurements, scale=None):
    output = image.copy()
    draw = ImageDraw.Draw(output)
    try:
        font = ImageFont.truetype("arial.ttf", 12)
    except OSError:
        font = ImageFont.load_default()
    for m in measurements:
        color = (255, 70, 40)
        if isinstance(m, VerticalMeasurement):
            if not m.complete:
                raise ValueError("垂直量測尚未完成兩處定位。")
            lines, ax = vertical_geometry(m)
            for line in lines:
                draw.line(line, fill=color, width=1)
            top, bottom = sorted((m.reference_y, m.groove_y))
            draw.line((ax, top, ax, bottom), fill=color, width=1)
            head = min(4, (bottom-top)/3)
            for y, sign in ((top, 1), (bottom, -1)):
                draw.line((ax-head/2, y+sign*head, ax, y, ax+head/2, y+sign*head), fill=color, width=1)
            label_x = min(m.reference_roi[0], m.groove_roi[0])
            y0 = min(m.reference_roi[1], m.groove_roi[1])
        else:
            _, y0, _, y1 = m.roi
            for x in (m.left, m.right):
                draw.line((x, y0, x, y1-1), fill=color, width=1)
            draw.line((m.left, m.y, m.right, m.y), fill=color, width=1)
            label_x = m.left
        label = label_for(m, scale)
        box = draw.textbbox((0, 0), label, font=font)
        tw, th = box[2]-box[0], box[3]-box[1]
        tx = max(0, min(label_x, image.width-tw-4))
        ty = max(0, min(y0-th-5, image.height-th-4))
        draw.rectangle((tx, ty, tx+tw+4, ty+th+4), fill="black")
        draw.text((tx+2-box[0], ty+2-box[1]), label, font=font, fill="yellow")
    return output


def export_results(image, path, measurements, folder, scale=None):
    if not measurements:
        raise ValueError("尚無已確認的量測。")
    if any(isinstance(m, VerticalMeasurement) and not m.complete for m in measurements):
        raise ValueError("垂直量測尚未完成兩處定位。")
    folder, stem = Path(folder), Path(path).stem
    index = 0
    while True:
        suffix = f"_{index}" if index else ""
        csv_path = folder / f"{stem}_measurements{suffix}.csv"
        png_path = folder / f"{stem}_annotated{suffix}.png"
        if csv_path.exists() or png_path.exists():
            index += 1
            continue
        try:
            csv_file = csv_path.open("x", newline="", encoding="utf-8-sig")
        except FileExistsError:
            index += 1
            continue
        try:
            png_file = png_path.open("xb")
        except FileExistsError:
            csv_file.close()
            csv_path.unlink()
            index += 1
            continue
        except Exception:
            csv_file.close()
            csv_path.unlink()
            raise
        break
    try:
        with csv_file, png_file:
            writer = csv.writer(csv_file)
            writer.writerow(["image", "id", "roi_left", "roi_top", "roi_right_exclusive",
                             "roi_bottom_exclusive", "left_x", "right_x", "line_y",
                             "width_pixel", "source", "nm_per_pixel", "width_nm",
                             "measurement_type", "reference_y", "groove_y",
                             "reference_roi_left", "reference_roi_top", "reference_roi_right_exclusive",
                             "reference_roi_bottom_exclusive", "groove_roi_left", "groove_roi_top",
                             "groove_roi_right_exclusive", "groove_roi_bottom_exclusive",
                             "distance_pixel", "distance_nm", "reference_source", "groove_source"])
            for m in measurements:
                nm = m.distance*scale if scale is not None else ""
                unit = scale if scale is not None else ""
                if isinstance(m, VerticalMeasurement):
                    original = [Path(path).name, m.number, *([""]*8), m.source, unit, ""]
                    extra = [m.kind, m.reference_y, m.groove_y, *m.reference_roi, *m.groove_roi,
                             m.distance, nm, m.reference_source, m.groove_source]
                else:
                    original = [Path(path).name, m.number, *m.roi, m.left, m.right, m.y,
                                m.width, m.source, unit, nm]
                    extra = [m.kind, "", "", *([""]*8), m.distance, nm, "", ""]
                writer.writerow(original + extra)
            annotated_image(image, measurements, scale).save(png_file, format="PNG")
    except Exception:
        csv_path.unlink(missing_ok=True)
        png_path.unlink(missing_ok=True)
        raise
    return csv_path, png_path


class App:
    def __init__(self, root):
        self.root = root
        root.title("TEM gate 水平／垂直量測")
        root.geometry("1200x780")
        self.image = self.path = None
        self.measurements = []
        self.pending = None
        self.next_id = 1
        self.zoom = 1.0
        self.ox = self.oy = 0.0
        self.drag = None
        self.manual_points = None
        self.mode = "horizontal"
        self.mode_var = tk.StringVar(value="水平寬度")
        self.vertical_target = "reference"
        self.vertical_manual = None
        self.dirty = False
        self.scale = tk.StringVar()
        self.status = tk.StringVar(value="開啟圖片後，框選單一橢圓；滾輪縮放，右鍵拖曳平移。")
        bar = ttk.Frame(root, padding=6)
        bar.pack(fill="x")
        for text, command in [("開啟圖片", self.open_image), ("符合視窗", self.fit),
                              ("確認量測", self.confirm),
                              ("取消框選", self.cancel), ("匯出", self.export)]:
            ttk.Button(bar, text=text, command=command).pack(side="left", padx=3)
        ttk.Label(bar, text="nm/pixel（選填）").pack(side="left", padx=5)
        ttk.Entry(bar, textvariable=self.scale, width=12).pack(side="left")
        mode_bar = ttk.Frame(root, padding=(6, 0, 6, 6))
        mode_bar.pack(fill="x")
        ttk.Label(mode_bar, text="量測模式").pack(side="left", padx=3)
        self.mode_box = ttk.Combobox(mode_bar, textvariable=self.mode_var,
                                    values=("水平寬度", "垂直距離"), state="readonly", width=12)
        self.mode_box.pack(side="left", padx=3)
        self.mode_box.bind("<<ComboboxSelected>>", self.mode_changed)
        self.manual_button = ttk.Button(mode_bar, text="手動指定兩邊", command=self.manual)
        self.manual_button.pack(side="left", padx=3)
        self.vertical_buttons = []
        for text, command in [("手動凹槽底端", lambda: self.manual("groove")),
                              ("重框橢圓", lambda: self.reselect_vertical("reference")),
                              ("重框凹槽", lambda: self.reselect_vertical("groove"))]:
            button = ttk.Button(mode_bar, text=text, command=command, state="disabled")
            button.pack(side="left", padx=3)
            self.vertical_buttons.append(button)
        body = ttk.Panedwindow(root, orient="horizontal")
        body.pack(fill="both", expand=True)
        self.canvas = tk.Canvas(body, background="#242424", highlightthickness=0)
        body.add(self.canvas, weight=4)
        panel = ttk.Frame(body, padding=6)
        body.add(panel, weight=1)
        ttk.Label(panel, text="已確認量測（匯出只包含此清單）").pack(anchor="w")
        self.table = ttk.Treeview(panel, columns=("id", "px", "nm", "source", "kind"), show="headings", height=16)
        for col, text, width in [("id", "編號", 40), ("px", "pixel", 65), ("nm", "nm", 65),
                                 ("source", "來源", 75), ("kind", "類型", 75)]:
            self.table.heading(col, text=text)
            self.table.column(col, width=width, anchor="center")
        self.table.pack(fill="both", expand=True)
        ttk.Button(panel, text="刪除選取量測", command=self.delete).pack(
            side="bottom", fill="x", pady=6, before=self.table)
        self.help_text = tk.StringVar()
        self.help_label = ttk.Label(panel, textvariable=self.help_text, justify="left", wraplength=310)
        self.help_label.pack(side="bottom", anchor="w", pady=8, before=self.table)
        self.update_mode_controls()
        self.status_label = ttk.Label(root, textvariable=self.status, padding=8, wraplength=1150)
        self.status_label.pack(side="bottom", fill="x", before=body)
        self.canvas.bind("<Configure>", lambda e: self.redraw())
        self.canvas.bind("<ButtonPress-1>", self.press)
        self.canvas.bind("<B1-Motion>", self.motion)
        self.canvas.bind("<ButtonRelease-1>", self.release)
        for button in (2, 3):
            self.canvas.bind(f"<ButtonPress-{button}>", self.pan_start)
            self.canvas.bind(f"<B{button}-Motion>", self.pan_move)
            self.canvas.bind(f"<ButtonRelease-{button}>", self.pan_end)
        self.canvas.bind("<MouseWheel>", self.wheel)
        self.canvas.bind("<Button-4>", lambda e: self.wheel(e, 1))
        self.canvas.bind("<Button-5>", lambda e: self.wheel(e, -1))
        root.bind("<Escape>", lambda e: self.cancel())
        root.bind("<Return>", lambda e: self.confirm())
        root.protocol("WM_DELETE_WINDOW", self.close)
        self.scale.trace_add("write", self.scale_changed)

    def update_mode_controls(self):
        vertical = self.mode == "vertical"
        self.mode_box.configure(state="disabled" if self.pending or self.drag else "readonly")
        self.manual_button.configure(text="手動橢圓底緣" if vertical else "手動指定兩邊")
        for button in self.vertical_buttons:
            button.configure(state="normal" if vertical else "disabled")
        instructions = ("1. 框選完整第三個橢圓並留白\n2. 框選黑色凹槽底端（B）\n"
                        "   上緣包含黑槽，下緣保留灰色背景\n   避開下方 U 形黑線\n"
                        "3. 放大檢查 A／B 水平線，可上下拖曳\n4. 按確認後再量下一組\n\n"
                        "A：橢圓黑色外圈最下緣\nB：黑色凹槽由暗轉亮的底端\n距離 = |B 高度 − A 高度|"
                        if vertical else
                        "1. 框選一個完整橢圓並留白\n2. 檢查輪廓與左右邊界\n"
                        "3. 拖曳邊界修正，或手動指定\n4. 按確認後再選下一個\n\n量測為外緣水平座標差。")
        self.help_text.set(instructions + "\n\n綠色：自動辨識輪廓\n黃色：待確認；紅色：已確認\n"
                           "Enter 確認；Esc 取消整筆\n滾輪縮放；右鍵／中鍵平移")

    def mode_changed(self, _event=None):
        self.set_mode("vertical" if self.mode_var.get() == "垂直距離" else "horizontal")

    def set_mode(self, mode):
        if mode not in ("horizontal", "vertical"):
            raise ValueError("未知量測模式。")
        if self.pending is not None or self.drag is not None:
            self.mode_var.set("垂直距離" if self.mode == "vertical" else "水平寬度")
            self.status.set("請先完成或取消目前量測，再切換模式。")
            return False
        self.mode = mode
        self.mode_var.set("垂直距離" if mode == "vertical" else "水平寬度")
        self.vertical_target, self.vertical_manual = "reference", None
        self.status.set(self.selection_prompt())
        self.redraw()
        return True

    def selection_prompt(self):
        return ("步驟 1：框選完整的第三個橢圓，四周留白。" if self.mode == "vertical"
                else "框選一個完整橢圓，四周留些空白。")

    def reset_pending(self):
        self.pending = self.manual_points = self.drag = None
        self.vertical_manual = None
        self.vertical_target = "reference"

    def to_image(self, x, y):
        return (x-self.ox)/self.zoom, (y-self.oy)/self.zoom

    def to_canvas(self, x, y):
        return x*self.zoom+self.ox, y*self.zoom+self.oy

    def current_scale(self):
        try:
            return parse_scale(self.scale.get())
        except ValueError:
            return None

    def scale_changed(self, *_):
        if self.measurements:
            self.dirty = True
        try:
            parse_scale(self.scale.get())
            self.status.set("換算比例已更新，套用到全部已確認量測。留白時使用 pixel。")
        except ValueError as exc:
            self.status.set(str(exc))
        self.refresh_table()
        self.redraw()

    def discard_ok(self):
        return not (self.dirty or self.pending) or messagebox.askyesno("尚有未儲存內容", "放棄未匯出的變更及待確認量測？", parent=self.root)

    def open_image(self):
        if not self.discard_ok():
            return
        path = filedialog.askopenfilename(filetypes=[("影像", "*.jpg *.jpeg *.png *.tif *.tiff"), ("所有檔案", "*.*")])
        if not path:
            return
        try:
            img = read_image(path)
        except Exception as exc:
            messagebox.showerror("無法讀取圖片", str(exc))
            return
        self.image, self.path = img, Path(path)
        self.measurements.clear()
        self.reset_pending()
        self.next_id = 1
        self.scale.set("")
        self.dirty = False
        self.refresh_table()
        self.fit()
        self.root.title(f"TEM gate 水平／垂直量測 — {self.path.name}")
        self.status.set(self.selection_prompt() + "每次開新圖都會清除換算比例。")

    def fit(self):
        if self.image is None:
            return
        cw, ch = max(1, self.canvas.winfo_width()), max(1, self.canvas.winfo_height())
        self.zoom = min(cw/self.image.width, ch/self.image.height)*0.95
        self.ox, self.oy = (cw-self.image.width*self.zoom)/2, (ch-self.image.height*self.zoom)/2
        self.redraw()

    def wheel(self, event, direction=None):
        if self.image is None or self.drag:
            return
        x, y = self.to_image(event.x, event.y)
        direction = direction if direction is not None else (1 if event.delta > 0 else -1)
        self.zoom = max(0.01, min(30, self.zoom*(1.2 if direction > 0 else 1/1.2)))
        self.ox, self.oy = event.x-x*self.zoom, event.y-y*self.zoom
        self.redraw()

    def pan_start(self, event):
        if self.drag is None:
            self.drag = ("pan", event.x, event.y, self.ox, self.oy)
            self.update_mode_controls()

    def pan_move(self, event):
        if self.drag and self.drag[0] == "pan":
            _, x, y, ox, oy = self.drag
            self.ox, self.oy = ox+event.x-x, oy+event.y-y
            self.redraw()

    def pan_end(self, event):
        if self.drag and self.drag[0] == "pan":
            self.drag = None
            self.update_mode_controls()

    def advance_vertical(self):
        m = self.pending
        self.vertical_manual = self.vertical_target = None
        if m.reference_y is None:
            self.vertical_manual = "reference"
        elif m.groove_roi is None:
            self.vertical_target = "groove"
        elif m.groove_y is None:
            self.vertical_manual = "groove"
        self.preview_status()

    def select_vertical_roi(self, roi):
        target = self.vertical_target
        if target == "reference":
            if self.pending is None:
                self.pending = VerticalMeasurement(roi)
            m = self.pending
            ring = detect_ring(self.image, roi, fallback=True)
            m.reference_roi = roi
            m.reference_contour = ring.contour if ring else None
            m.reference_y = float(ring.contour[:, 1].max()) if ring else None
            m.reference_source = "auto" if ring else "unresolved"
        elif target == "groove":
            m = self.pending
            groove = detect_groove(self.image, roi)
            m.groove_roi = roi
            m.groove_contour = groove.contour if groove else None
            m.groove_y = groove.y if groove else None
            m.groove_source = "auto" if groove else "unresolved"
        self.advance_vertical()

    def reselect_vertical(self, target):
        if self.mode != "vertical":
            return
        if target == "groove" and (self.pending is None or self.pending.reference_y is None):
            self.status.set("請先框選並定位橢圓底緣，再框選凹槽。")
            return
        self.vertical_target, self.vertical_manual, self.drag = target, None, None
        self.status.set("請重新框選完整橢圓。" if target == "reference"
                        else "請重新框選黑色凹槽底端，包含下方灰色背景，避開 U 形黑線。")
        self.redraw()

    def set_vertical_height(self, target, y):
        m = self.pending
        roi = getattr(m, target+"_roi")
        setattr(m, target+"_y", max(roi[1], min(roi[3]-1, y)))
        source = "manual_corrected" if getattr(m, target+"_contour") is not None else "manual"
        setattr(m, target+"_source", source)

    def press_vertical(self, x, y):
        m = self.pending
        if self.vertical_manual is not None and m is not None:
            target = self.vertical_manual
            x0, y0, x1, y1 = getattr(m, target+"_roi")
            if not (x0 <= x <= x1-1 and y0 <= y <= y1-1):
                self.status.set("請在對應黃色框內點選高度。")
                return
            self.set_vertical_height(target, y)
            self.advance_vertical()
        elif self.vertical_target is not None:
            if 0 <= x < self.image.width and 0 <= y < self.image.height:
                self.drag = ("roi", x, y, x, y)
        elif m is not None:
            # Hit-test inside each original ROI so close A/B lines remain distinguishable.
            hits = []
            for target in ("reference", "groove"):
                roi, height = getattr(m, target+"_roi"), getattr(m, target+"_y")
                if roi is not None and height is not None and roi[0] <= x <= roi[2]-1:
                    distance = abs(y-height)*self.zoom
                    if distance <= 8:
                        hits.append((distance, target))
            if hits:
                self.drag = ("height", min(hits)[1])
            else:
                self.status.set("可在各框內拖曳 A／B 水平線；請確認或取消後再量下一組。")
        self.redraw()

    def press(self, event):
        if self.image is None:
            return
        if self.drag is not None:
            return
        self.canvas.focus_set()
        x, y = self.to_image(event.x, event.y)
        if self.mode == "vertical":
            self.press_vertical(x, y)
            return
        if self.manual_points is not None and self.pending:
            x0, y0, x1, y1 = self.pending.roi
            if not (x0 <= x <= x1-1 and y0 <= y <= y1-1):
                self.status.set("請在黃色框選範圍內點選端點。")
                return
            self.manual_points.append(x)
            if len(self.manual_points) == 2:
                left, right = sorted(self.manual_points)
                if right-left < 0.01:
                    self.manual_points = []
                    self.status.set("兩個端點不能相同，請重新點選。")
                    return
                self.pending.left, self.pending.right = left, right
                self.pending.source = "manual_corrected" if self.pending.contour is not None else "manual"
                self.manual_points = None
                self.preview_status()
            else:
                self.status.set("請點選另一側邊界。")
            self.redraw()
            return
        if self.pending:
            m = self.pending
            if m.roi[1]-8/self.zoom <= y <= m.roi[3]+8/self.zoom:
                side = min(("left", "right"), key=lambda s: abs(x-getattr(m, s)))
                if abs(x-getattr(m, side))*self.zoom <= 8:
                    self.drag = ("edge", side)
                    return
            self.status.set("目前有待確認量測；請先確認或取消，再框選下一個。")
            return
        if 0 <= x < self.image.width and 0 <= y < self.image.height:
            self.drag = ("roi", x, y, x, y)
            self.update_mode_controls()

    def motion(self, event):
        if not self.drag or self.image is None:
            return
        x, y = self.to_image(event.x, event.y)
        if self.drag[0] == "roi":
            self.drag = (*self.drag[:3], max(0, min(self.image.width, x)), max(0, min(self.image.height, y)))
        elif self.drag[0] == "edge" and self.pending:
            m, side = self.pending, self.drag[1]
            if side == "left":
                m.left = max(m.roi[0], min(m.right-0.01, x))
            else:
                m.right = min(m.roi[2]-1, max(m.left+0.01, x))
            m.source = "manual_corrected" if m.contour is not None else "manual"
            self.preview_status()
        elif self.drag[0] == "height" and isinstance(self.pending, VerticalMeasurement):
            self.set_vertical_height(self.drag[1], y)
            self.preview_status()
        self.redraw()

    def release(self, event):
        if not self.drag or self.drag[0] == "pan":
            return
        self.motion(event)
        drag, self.drag = self.drag, None
        if drag[0] == "roi":
            _, ax, ay, bx, by = drag
            roi = (math.floor(min(ax,bx)), math.floor(min(ay,by)), math.ceil(max(ax,bx)), math.ceil(max(ay,by)))
            if min(roi[2]-roi[0], roi[3]-roi[1]) < 7:
                self.status.set("框選範圍太小，請至少選取 7 × 7 pixel。")
            elif self.mode == "vertical":
                self.select_vertical_roi(roi)
            else:
                self.pending = detect_ring(self.image, roi)
                if self.pending is None:
                    self.pending = Measurement(roi, roi[0], roi[2]-1, "unresolved")
                    self.manual_points = []
                    self.status.set("未找到完整外輪廓。請在框內點選左右兩側邊界，或按取消重新框選。")
                else:
                    self.preview_status()
        self.redraw()

    def preview_status(self):
        if isinstance(self.pending, VerticalMeasurement):
            m = self.pending
            if self.vertical_manual:
                name = "A：橢圓黑圈最下緣" if self.vertical_manual == "reference" else "B：黑槽由暗轉亮的底端"
                self.status.set(f"請在對應框內點選{name}，或按重框重新辨識；完成前不能確認。")
            elif self.vertical_target == "groove":
                self.status.set(f"A 高度：{m.reference_y:.2f} px。步驟 2：框選黑色凹槽底端，上緣含黑槽、下緣留灰色背景，避開 U 形黑線。")
            elif self.vertical_target == "reference":
                self.status.set("請重新框選完整第三個橢圓。")
            elif m.complete:
                self.status.set(f"待確認垂直距離：{label_for(m, self.current_scale())}（A={m.reference_y:.2f}，B={m.groove_y:.2f}）。可在兩個框內上下拖曳基準線。")
            return
        if self.pending:
            self.status.set(f"待確認寬度：{self.pending.width:.2f} pixel。可拖曳左右線修正，確認後才會儲存。")

    def manual(self, target="reference"):
        if self.mode == "vertical":
            if self.pending is None or getattr(self.pending, target+"_roi") is None:
                self.status.set("請先框選對應的橢圓或凹槽區域，再手動指定高度。")
                return
            self.vertical_manual, self.vertical_target, self.drag = target, None, None
            self.preview_status()
            self.redraw()
            return
        if self.pending is None:
            self.status.set("請先框選單一橢圓。")
            return
        self.manual_points = []
        self.status.set("在框內依序點選兩側邊界；計算水平距離，點選順序不限。")

    def cancel(self):
        self.reset_pending()
        self.status.set("已取消待確認內容。" + self.selection_prompt())
        self.redraw()

    def confirm(self):
        if self.pending is None:
            return
        if self.drag is not None:
            self.status.set("請先放開滑鼠，完成目前操作後再確認。")
            return
        if isinstance(self.pending, VerticalMeasurement):
            if not self.pending.complete or self.vertical_manual is not None or self.vertical_target is not None:
                self.status.set("請先完成橢圓底緣與凹槽底端兩處定位，再確認垂直量測。")
                return
        if self.manual_points is not None or self.pending.source == "unresolved":
            self.status.set("請先完成手動兩端點指定，再確認量測。")
            return
        self.pending.number = self.next_id
        self.next_id += 1
        self.measurements.append(self.pending)
        self.reset_pending()
        self.dirty = True
        self.refresh_table()
        self.redraw()
        self.status.set("量測已加入清單。" + self.selection_prompt())

    def delete(self):
        ids = {int(item) for item in self.table.selection()}
        if ids:
            self.measurements = [m for m in self.measurements if m.number not in ids]
            self.dirty = True
            self.refresh_table()
            self.redraw()

    def refresh_table(self):
        self.table.delete(*self.table.get_children())
        scale = self.current_scale()
        names = {"auto": "自動", "manual": "手動", "manual_corrected": "人工修正"}
        for m in self.measurements:
            self.table.insert("", "end", iid=str(m.number), values=(m.number, f"{m.distance:.2f}",
                f"{m.distance*scale:.2f}" if scale is not None else "—", names[m.source],
                "垂直距離" if isinstance(m, VerticalMeasurement) else "水平寬度"))

    def redraw(self):
        self.update_mode_controls()
        self.canvas.delete("all")
        if self.image is None:
            return
        size = (max(1, self.canvas.winfo_width()), max(1, self.canvas.winfo_height()))
        # Render only the viewport, keeping memory bounded even at high zoom.
        view = self.image.transform(size, Image.Transform.AFFINE,
            (1/self.zoom, 0, -self.ox/self.zoom, 0, 1/self.zoom, -self.oy/self.zoom),
            resample=Image.Resampling.BILINEAR, fillcolor=(36,36,36))
        self.photo = ImageTk.PhotoImage(view)
        self.canvas.create_image(0, 0, image=self.photo, anchor="nw")
        for m in self.measurements:
            self.draw_measurement(m, "#ff6548")
        if isinstance(self.pending, VerticalMeasurement):
            m = self.pending
            for target, name in (("reference", "A"), ("groove", "B")):
                roi = getattr(m, target+"_roi")
                if roi is None:
                    continue
                self.canvas.create_rectangle(*self.to_canvas(*roi[:2]), *self.to_canvas(*roi[2:]),
                                             outline="yellow", dash=(4, 3))
                self.canvas.create_text(*self.to_canvas(roi[0], roi[1]), text=name, fill="yellow", anchor="nw")
                contour = getattr(m, target+"_contour")
                if contour is not None:
                    coords = [v for point in contour for v in self.to_canvas(*point)]
                    if len(coords) >= 6:
                        self.canvas.create_polygon(*coords, fill="", outline="#55ff77", width=1)
            self.draw_measurement(m, "yellow")
        elif self.pending:
            m = self.pending
            self.canvas.create_rectangle(*self.to_canvas(*m.roi[:2]), *self.to_canvas(*m.roi[2:]), outline="yellow", dash=(4,3))
            if m.contour is not None:
                coords = [v for point in m.contour for v in self.to_canvas(*point)]
                if len(coords) >= 6:
                    self.canvas.create_polygon(*coords, fill="", outline="#55ff77", width=1)
            if m.source != "unresolved":
                self.draw_measurement(m, "yellow")
            if self.manual_points:
                x = self.manual_points[0]
                self.canvas.create_line(*self.to_canvas(x,m.roi[1]), *self.to_canvas(x,m.roi[3]-1), fill="cyan", width=2)
        if self.drag and self.drag[0] == "roi":
            self.canvas.create_rectangle(*self.to_canvas(*self.drag[1:3]), *self.to_canvas(*self.drag[3:5]), outline="yellow")

    def draw_measurement(self, m, color):
        if isinstance(m, VerticalMeasurement):
            lines, ax = vertical_geometry(m)
            for x0, y0, x1, y1 in lines:
                self.canvas.create_line(*self.to_canvas(x0, y0), *self.to_canvas(x1, y1), fill=color, width=2)
            if not m.complete:
                return
            head = min(8, m.distance*self.zoom/3)
            self.canvas.create_line(*self.to_canvas(ax, m.reference_y), *self.to_canvas(ax, m.groove_y),
                                    fill=color, arrow="both", arrowshape=(head, head, min(3, head/2)))
            x, y = self.to_canvas(min(m.reference_roi[0], m.groove_roi[0]),
                                  min(m.reference_roi[1], m.groove_roi[1]))
        else:
            for x in (m.left, m.right):
                self.canvas.create_line(*self.to_canvas(x,m.roi[1]), *self.to_canvas(x,m.roi[3]-1), fill=color, width=2)
            self.canvas.create_line(*self.to_canvas(m.left,m.y), *self.to_canvas(m.right,m.y), fill=color, arrow="both")
            x, y = self.to_canvas(m.left,m.roi[1])
        label = label_for(m, self.current_scale()) + ("（待確認）" if not m.number else "")
        item = self.canvas.create_text(max(2,x), max(2,y-22), text=label, fill=color, anchor="nw")
        box = self.canvas.bbox(item)
        bg = self.canvas.create_rectangle(box, fill="black", outline="")
        self.canvas.tag_lower(bg,item)

    def export(self):
        if not self.measurements:
            messagebox.showinfo("尚無量測", "請先確認至少一筆量測。")
            return
        try:
            scale = parse_scale(self.scale.get())
        except ValueError as exc:
            messagebox.showerror("換算比例錯誤", str(exc))
            return
        folder = filedialog.askdirectory(initialdir=str(self.path.parent), title="選擇匯出資料夾")
        if not folder:
            return
        try:
            csv_path, png_path = export_results(self.image, self.path, self.measurements, folder, scale)
        except Exception as exc:
            messagebox.showerror("匯出失敗", str(exc))
            return
        self.dirty = False
        self.status.set(f"已匯出 {csv_path.name} 與 {png_path.name}；僅包含已確認量測。")

    def close(self):
        if self.discard_ok():
            self.root.destroy()


if __name__ == "__main__":
    root = tk.Tk()
    App(root)
    root.mainloop()
