import csv
import tempfile
import tkinter as tk
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import cv2
import numpy as np
from PIL import Image

from tem_gate_measure import (App, Measurement, VerticalMeasurement, detect_groove, detect_ring,
                              export_results, parse_scale, read_image)


def synthetic():
    pixels = np.full((100, 150, 3), 210, np.uint8)
    cv2.ellipse(pixels, (80, 50), (40, 15), 0, 0, 360, (40, 40, 40), -1)
    cv2.ellipse(pixels, (80, 50), (35, 10), 0, 0, 360, (150, 150, 150), -1)
    return Image.fromarray(pixels)


REFERENCE_ROI = (17, 35, 94, 77)
GROOVE_ROI = (108, 45, 155, 92)
version="10.10.1"

def vertical_synthetic(noise=0):
    pixels = np.full((140, 200, 3), 190, np.uint8) #fullone
    cv2.ellipse(pixels, (55, 55), (30, 12), 0, 0, 360, (30, 30, 30), -1)
    cv2.ellipse(pixels, (55, 55), (25, 7), 0, 0, 360, (140, 140, 140), -1)
    pixels[:76, 122:139] = 20  # B is the transition at y=75.5.
    cv2.polylines(pixels, [np.array([[108, 100], [118, 100], [124, 110],
                                   [137, 110], [143, 100], [155, 100]])], False, (0, 0, 0), 3)
    if noise:
        rng = np.random.default_rng(42)
        pixels = np.clip(pixels.astype(float) + rng.normal(0, noise, pixels.shape), 0, 255).astype(np.uint8)
    return Image.fromarray(pixels)


def vertical_measurement(image, number=1):
    ring = detect_ring(image, REFERENCE_ROI, fallback=True)
    groove = detect_groove(image, GROOVE_ROI)
    return VerticalMeasurement(REFERENCE_ROI, GROOVE_ROI, float(ring.contour[:, 1].max()),
                               groove.y, 'auto', 'auto', ring.contour, groove.contour, number)


class VerticalMeasurementTests(unittest.TestCase):
    def test_known_bottoms_distance_and_noise(self):
        for noise in (0, 8):
            with self.subTest(noise=noise):
                image = vertical_synthetic(noise)
                original = np.asarray(image).copy()
                m = vertical_measurement(image)
                self.assertLessEqual(abs(m.reference_y - 67), 2)
                self.assertLessEqual(abs(m.groove_y - 75.5), 2)
                self.assertLessEqual(abs(m.distance - 8.5), 2)
                self.assertEqual(m.source, 'auto')
                np.testing.assert_array_equal(np.asarray(image), original)

    def test_lower_u_cannot_replace_groove_bottom(self):
        image = vertical_synthetic()
        # Deliberately include a much darker U line below the groove.
        groove = detect_groove(image, (108, 45, 155, 120))
        self.assertIsNotNone(groove)
        self.assertLessEqual(abs(groove.y - 75.5), 2)
        self.assertIsNone(detect_groove(image, (108, 95, 155, 120)))

    def test_blank_low_contrast_truncated_and_invalid_regions(self):
        blank = Image.new('RGB', (200, 140), 'white')
        low = np.full((140, 200, 3), 100, np.uint8)
        low[:76, 122:139] = 92
        self.assertIsNone(detect_groove(blank, GROOVE_ROI))
        self.assertIsNone(detect_groove(Image.fromarray(low), GROOVE_ROI))
        self.assertIsNone(detect_groove(vertical_synthetic(), (108, 45, 155, 72)))
        for roi in ((-1, 0, 20, 20), (0, 0, 4, 4), (0, 0, 201, 140), (20, 20, 10, 10)):
            self.assertIsNone(detect_groove(blank, roi))
        self.assertIsNone(detect_ring(vertical_synthetic(), (45, 35, 94, 77), fallback=True))

    def test_ambiguous_two_stage_transition_needs_manual_input(self):
        pixels = np.full((100, 80, 3), 190, np.uint8)
        pixels[:35, 30:50] = 20
        pixels[35:49, 30:50] = 85
        pixels[49:, 30:50] = 150
        self.assertIsNone(detect_groove(Image.fromarray(pixels), (15, 10, 65, 75)))

    def test_original_tem_ring_fallback_and_b_position(self):
        image = read_image(Path(__file__).with_name('TEM.jpg'))
        for cx in (47, 139, 230, 325, 415, 507, 597, 691):
            with self.subTest(column_x=cx):
                ring = detect_ring(image, (cx-28, 92, cx+29, 128), fallback=True)
                self.assertIsNotNone(ring)
                self.assertTrue(115 <= ring.contour[:, 1].max() <= 123)
        roi = (202, 92, 259, 128)
        self.assertIsNone(detect_ring(image, roi))
        ring = detect_ring(image, roi, fallback=True)
        groove = detect_groove(image, (263, 102, 292, 138))
        self.assertIsNotNone(groove)
        self.assertLessEqual(abs(ring.contour[:, 1].max()-119), 2)
        self.assertLessEqual(abs(groove.y-124), 2)
        self.assertTrue(3 <= groove.y-ring.contour[:, 1].max() <= 6)
        for dx, dy in ((-2, -2), (0, 0), (2, 2)):
            candidate = detect_groove(image, (263+dx, 102+dy, 292+dx, 138+dy))
            self.assertTrue(candidate is None or 121 <= candidate.y <= 126)

    def test_mixed_export_keeps_width_fields_and_vertical_geometry(self):
        image = vertical_synthetic()
        original = np.asarray(image).copy()
        horizontal = Measurement((20, 20, 90, 80), 25, 85, 'manual', number=1)
        vertical = vertical_measurement(image, number=2)
        with tempfile.TemporaryDirectory() as temp:
            csv_path, png_path = export_results(image, '測試.png', [horizontal, vertical], temp, 0.2)
            with csv_path.open(encoding='utf-8-sig', newline='') as stream:
                rows = list(csv.DictReader(stream))
            self.assertEqual(len(rows), 2)
            self.assertTrue(all(None not in row for row in rows))
            self.assertEqual(rows[0]['measurement_type'], 'horizontal_width')
            self.assertEqual(float(rows[0]['width_pixel']), 60)
            self.assertEqual(float(rows[0]['width_nm']), 12)
            row = rows[1]
            self.assertEqual(row['measurement_type'], 'vertical_distance')
            for field in ('roi_left', 'roi_top', 'left_x', 'right_x', 'line_y', 'width_pixel', 'width_nm'):
                self.assertEqual(row[field], '')
            self.assertEqual(float(row['reference_y']), vertical.reference_y)
            self.assertEqual(float(row['groove_y']), vertical.groove_y)
            self.assertEqual(float(row['distance_pixel']), vertical.distance)
            self.assertAlmostEqual(float(row['distance_nm']), vertical.distance*0.2)
            self.assertEqual(int(row['groove_roi_top']), GROOVE_ROI[1])
            self.assertEqual(row['reference_source'], 'auto')
            with Image.open(png_path) as annotated:
                self.assertEqual(annotated.size, image.size)
                self.assertEqual(annotated.getpixel((18, int(vertical.reference_y))), (255, 70, 40))
                self.assertEqual(annotated.getpixel((110, int(vertical.groove_y))), (255, 70, 40))
            second, _ = export_results(image, '測試.png', [vertical], temp)
            self.assertNotEqual(second, csv_path)
            with second.open(encoding='utf-8-sig', newline='') as stream:
                self.assertEqual(next(csv.DictReader(stream))['distance_nm'], '')
        np.testing.assert_array_equal(np.asarray(image), original)

    def test_incomplete_not_exported_and_absolute_distance(self):
        m = VerticalMeasurement(REFERENCE_ROI)
        self.assertIsNone(m.distance)
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaisesRegex(ValueError, '兩處定位'):
                export_results(vertical_synthetic(), 'x.png', [m], temp)
            self.assertEqual(list(Path(temp).iterdir()), [])
        m.groove_roi = GROOVE_ROI
        m.reference_y, m.groove_y = 70, 60
        m.reference_source = m.groove_source = 'manual'
        self.assertEqual(m.distance, 10)
        self.assertEqual(m.source, 'manual')
        m.groove_y = 70
        self.assertEqual(m.distance, 0)


class MeasurementTests(unittest.TestCase):
    def test_synthetic_outer_width(self):
        image = synthetic()
        before = np.asarray(image).copy()
        m = detect_ring(image, (20, 20, 141, 81))
        self.assertIsNotNone(m)
        self.assertLessEqual(abs(m.width - 80), 2)
        self.assertEqual(m.width, m.right - m.left)
        np.testing.assert_array_equal(np.asarray(image), before)

    def test_blank_truncated_and_small_roi(self):
        self.assertIsNone(detect_ring(Image.new('RGB', (160, 100), 'white'), (20, 20, 141, 81)))
        self.assertIsNone(detect_ring(synthetic(), (60, 20, 141, 81)))
        self.assertIsNone(detect_ring(synthetic(), (0, 0, 3, 3)))

    def test_scale_validation(self):
        self.assertIsNone(parse_scale(' '))
        self.assertEqual(parse_scale('0.1') * 50, 5)
        for value in ('0', '-1', 'nan', 'inf', 'abc'):
            with self.assertRaises(ValueError):
                parse_scale(value)

    def test_export_unicode_collision_and_units(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            source = folder / '測試圖片.png'
            synthetic().save(source)
            img = read_image(source)
            m = Measurement((20, 20, 141, 81), 40, 90, 'manual', number=1)
            csv_path, png_path = export_results(img, source, [m], folder, 0.1)
            original_csv = csv_path.read_bytes()
            with csv_path.open(encoding='utf-8-sig', newline='') as stream:
                row = next(csv.DictReader(stream))
            self.assertEqual(row['image'], '測試圖片.png')
            self.assertEqual(float(row['width_pixel']), 50)
            self.assertEqual(float(row['width_nm']), 5)
            with Image.open(png_path) as annotated:
                self.assertEqual(annotated.size, img.size)
                self.assertEqual(annotated.getpixel((40, 50)), (255, 70, 40))
            second_csv, second_png = export_results(img, source, [m], folder)
            self.assertNotEqual(csv_path, second_csv)
            self.assertNotEqual(png_path, second_png)
            self.assertEqual(original_csv, csv_path.read_bytes())
            with second_csv.open(encoding='utf-8-sig', newline='') as stream:
                row = next(csv.DictReader(stream))
                self.assertEqual(row['width_nm'], '')
            with self.assertRaises(ValueError):
                export_results(img, source, [], folder)

    def test_tiff_frames(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / '多頁.tiff'
            synthetic().save(path, save_all=True, append_images=[synthetic()])
            with self.assertRaisesRegex(ValueError, '多頁'):
                read_image(path)
            single = Path(temp) / '單張.tiff'
            synthetic().save(single)
            self.assertEqual(read_image(single).size, (160, 100))

    def test_sample_tem(self):
        path = Path(__file__).with_name('TEM.jpg')
        if not path.exists():
            self.skipTest('TEM.jpg unavailable')
        img = read_image(path)
        for roi in [(22, 37, 73, 65), (205, 36, 253, 64)]:
            m = detect_ring(img, roi)
            self.assertIsNotNone(m)
            self.assertTrue(roi[0] < m.left < m.right < roi[2]-1)
        # Blurred ring must either produce an in-bounds candidate or allow manual fallback.
        roi = (668, 35, 718, 64)
        m = detect_ring(img, roi)
        self.assertTrue(m is None or roi[0] <= m.left < m.right < roi[2])


class GuiTests(unittest.TestCase):
    def setUp(self):
        self.root = tk.Tk()
        self.root.withdraw()
        self.app = App(self.root)
        self.app.image = synthetic()
        self.app.zoom = 2
        self.app.ox, self.app.oy = 10, 20

    def tearDown(self):
        # Drain ttk theme/layout callbacks before destroying this test's interpreter.
        self.root.update_idletasks()
        self.root.destroy()

    def event_at(self, x, y):
        cx, cy = self.app.to_canvas(x, y)
        return SimpleNamespace(x=cx, y=cy)

    def select(self, roi):
        self.app.press(self.event_at(*roi[:2]))
        self.app.release(self.event_at(*roi[2:]))

    def test_selection_zoom_manual_confirm_delete_cancel(self):
        app = self.app
        self.select((20, 20, 141, 81))
        width = app.pending.width
        app.wheel(self.event_at(80, 50), 1)
        self.assertEqual(app.pending.width, width)
        self.assertAlmostEqual(app.to_image(*app.to_canvas(40, 50))[0], 40)
        app.manual()
        app.press(self.event_at(40, 50))
        app.confirm()
        self.assertEqual(len(app.measurements), 0)
        app.press(self.event_at(90, 50))
        app.confirm()
        self.assertAlmostEqual(app.measurements[0].width, 50)
        self.assertEqual(app.measurements[0].source, 'manual_corrected')
        app.scale.set('0.1')
        self.assertEqual(app.table.item('1', 'values')[2], '5.00')
        app.table.selection_set('1')
        app.delete()
        self.assertFalse(app.measurements)
        self.select((20, 20, 141, 81))
        app.cancel()
        self.assertIsNone(app.pending)
        self.select((20, 20, 141, 81))
        app.confirm()
        self.assertEqual(app.measurements[0].number, 2)

    def test_fallback_and_edge_drag(self):
        app = self.app
        app.image = Image.new('RGB', (160, 100), 'white')
        self.select((20, 20, 141, 81))
        app.confirm()
        self.assertFalse(app.measurements)
        app.press(self.event_at(40, 50))
        app.press(self.event_at(90, 50))
        app.press(self.event_at(40, 50))
        app.release(self.event_at(45, 50))
        self.assertAlmostEqual(app.pending.width, 45)
        app.confirm()
        self.assertEqual(app.measurements[0].source, 'manual')

    def start_vertical(self):
        self.app.image = vertical_synthetic()
        self.assertTrue(self.app.set_mode('vertical'))
        self.select(REFERENCE_ROI)

    def test_vertical_steps_mode_guard_and_view_transforms(self):
        app = self.app
        self.start_vertical()
        self.assertIsInstance(app.pending, VerticalMeasurement)
        self.assertEqual(app.vertical_target, 'groove')
        app.confirm()
        self.assertEqual(app.measurements, [])
        self.assertFalse(app.set_mode('horizontal'))
        self.assertEqual(app.mode_var.get(), '垂直距離')
        self.select(GROOVE_ROI)
        self.assertTrue(app.pending.complete)
        distance = app.pending.distance
        app.wheel(self.event_at(130, 75), 1)
        event = self.event_at(130, 75)
        app.pan_start(event)
        app.pan_move(SimpleNamespace(x=event.x+20, y=event.y-30))
        app.pan_end(event)
        self.assertEqual(app.pending.distance, distance)
        app.scale.set('0.2')
        app.confirm()
        self.assertEqual(len(app.measurements), 1)
        values = app.table.item('1', 'values')
        self.assertEqual(values[2], f'{distance*0.2:.2f}')
        self.assertEqual(values[4], '垂直距離')
        self.assertTrue(app.set_mode('horizontal'))
        app.table.selection_set('1')
        app.delete()
        self.assertEqual(app.measurements, [])

    def test_vertical_instructions_and_status_fit_default_window(self):
        app = self.app
        self.start_vertical()
        self.root.deiconify()
        self.root.update()
        self.assertTrue(app.status_label.winfo_ismapped())
        self.assertGreater(app.status_label.winfo_width(), 100)
        self.assertLessEqual(app.status_label.winfo_y()+app.status_label.winfo_height(), self.root.winfo_height())
        self.assertEqual(app.help_label.winfo_height(), app.help_label.winfo_reqheight())
        self.assertGreater(app.table.winfo_height(), 50)
        self.assertGreater(app.canvas.winfo_height(), 200)

    def test_vertical_drag_manual_reselect_and_cancel(self):
        app = self.app
        self.start_vertical()
        self.select(GROOVE_ROI)
        app.press(self.event_at(30, app.pending.reference_y))
        app.release(self.event_at(30, 65.25))
        self.assertAlmostEqual(app.pending.reference_y, 65.25)
        self.assertEqual(app.pending.reference_source, 'manual_corrected')
        app.press(self.event_at(130, app.pending.groove_y))
        app.release(self.event_at(130, 500))
        self.assertEqual(app.pending.groove_y, GROOVE_ROI[3]-1)
        app.manual('groove')
        app.confirm()
        self.assertEqual(app.measurements, [])
        app.press(self.event_at(5, 5))
        self.assertEqual(app.vertical_manual, 'groove')
        app.press(self.event_at(130, 75.5))
        self.assertAlmostEqual(app.pending.distance, 10.25)
        app.reselect_vertical('reference')
        app.confirm()
        self.assertEqual(app.measurements, [])
        self.select(REFERENCE_ROI)
        self.assertIsNone(app.vertical_target)
        self.assertEqual(app.pending.reference_source, 'auto')
        self.assertEqual(app.pending.groove_source, 'manual_corrected')
        app.confirm()
        self.assertEqual(app.measurements[0].source, 'manual_corrected')
        self.select(REFERENCE_ROI)
        app.cancel()
        self.assertIsNone(app.pending)
        self.assertIsNone(app.vertical_manual)
        self.assertEqual(app.vertical_target, 'reference')
        self.assertTrue(app.set_mode('horizontal'))

    def test_vertical_failed_detection_manual_fallback(self):
        app = self.app
        app.image = Image.new('RGB', (200, 140), 'white')
        app.set_mode('vertical')
        self.select(REFERENCE_ROI)
        self.assertEqual(app.vertical_manual, 'reference')
        app.confirm()
        self.assertEqual(app.measurements, [])
        app.reselect_vertical('groove')
        self.assertEqual(app.vertical_manual, 'reference')
        app.press(self.event_at(50, 67))
        self.assertEqual(app.vertical_target, 'groove')
        self.select(GROOVE_ROI)
        self.assertEqual(app.vertical_manual, 'groove')
        app.confirm()
        self.assertEqual(app.measurements, [])
        app.press(self.event_at(130, 75.5))
        self.assertEqual(app.pending.distance, 8.5)
        app.confirm()
        self.assertEqual(app.measurements[0].source, 'manual')

    def test_vertical_failed_groove_can_be_reframed(self):
        app = self.app
        self.start_vertical()
        self.select((108, 45, 155, 72))
        self.assertEqual(app.vertical_manual, 'groove')
        app.reselect_vertical('groove')
        self.select(GROOVE_ROI)
        self.assertTrue(app.pending.complete)
        app.confirm()
        self.assertEqual(app.measurements[0].source, 'auto')

    def test_vertical_equal_heights_and_mode_guard_during_selection(self):
        app = self.app
        app.image = vertical_synthetic()
        app.set_mode('vertical')
        app.press(self.event_at(*REFERENCE_ROI[:2]))
        self.assertFalse(app.set_mode('horizontal'))
        app.release(self.event_at(*REFERENCE_ROI[2:]))
        self.select(GROOVE_ROI)
        app.manual('groove')
        app.press(self.event_at(130, app.pending.reference_y))
        self.assertEqual(app.pending.distance, 0)
        app.confirm()
        self.assertEqual(app.measurements[0].distance, 0)

    def test_export_ignores_pending_vertical_and_open_resets_state(self):
        app = self.app
        self.start_vertical()
        self.select(GROOVE_ROI)
        app.confirm()
        app.path = Path('test.png')
        self.select(REFERENCE_ROI)
        app.scale.set('0.1')
        with tempfile.TemporaryDirectory() as temp:
            with patch('tem_gate_measure.filedialog.askdirectory', return_value=temp):
                app.export()
            with next(Path(temp).glob('*.csv')).open(encoding='utf-8-sig', newline='') as stream:
                self.assertEqual(len(list(csv.DictReader(stream))), 1)
            self.assertIsNotNone(app.pending)
            new_path = Path(temp)/'next.png'
            vertical_synthetic().save(new_path)
            with patch('tem_gate_measure.messagebox.askyesno', return_value=True), \
                    patch('tem_gate_measure.filedialog.askopenfilename', return_value=str(new_path)):
                app.open_image()
        self.assertIsNone(app.pending)
        self.assertEqual(app.measurements, [])
        self.assertEqual(app.scale.get(), '')
        self.assertEqual(app.vertical_target, 'reference')
        self.assertEqual(app.next_id, 1)


if __name__ == '__main__':
    unittest.main()
