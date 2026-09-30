function tests = test_tem_gate_measure_matlab
% Run: results = runtests('test_tem_gate_measure_matlab.m'); assertSuccess(results)
tests = functiontests(localfunctions);
end

function setup(testCase)
testCase.TestData.Folder = tempname;
mkdir(testCase.TestData.Folder);
testCase.TestData.App = [];
end

function teardown(testCase)
app = testCase.TestData.App;
if ~isempty(app) && isvalid(app), delete(app); end
folder = testCase.TestData.Folder;
% Delete only this test's own directory underneath MATLAB's temporary root.
assert(strcmpi(fileparts(folder), fileparts(fullfile(tempdir, 'placeholder'))));
if isfolder(folder), rmdir(folder, 's'); end
end

function image = synthetic(noise)
if nargin < 1, noise = 0; end
[x, y] = meshgrid(0:199, 0:139);
gray = 190*ones(140, 200);
gray(((x-55)/30).^2+((y-55)/12).^2 <= 1) = 30;
gray(((x-55)/25).^2+((y-55)/7).^2 <= 1) = 140;
gray(1:76, 123:139) = 20;
% A lower, darker U-shaped line that must not be mistaken for B.
gray(100:109, 119:122) = 0; gray(109:112, 122:140) = 0; gray(100:109, 140:143) = 0;
if noise > 0
    previous = rng; restore = onCleanup(@() rng(previous));
    rng(42); gray = gray+noise*randn(size(gray));
end
image = repmat(uint8(gray), 1, 1, 3);
end

function roi = referenceROI
roi = [17 35 94 77];
end

function roi = grooveROI
roi = [108 45 155 92];
end

function m = verticalMeasurement(image, number)
ring = tem_gate_measure_matlab.detectRing(image, referenceROI(), true);
groove = tem_gate_measure_matlab.detectGroove(image, grooveROI());
assert(~isempty(ring) && ~isempty(groove), 'Synthetic feature detection failed.');
m = tem_gate_measure_matlab.newMeasurement("vertical_distance");
m.reference_roi = referenceROI(); m.groove_roi = grooveROI();
m.reference_y = max(ring.contour(:, 2)); m.groove_y = groove.y;
m.reference_contour = ring.contour; m.groove_contour = groove.contour;
m.reference_source = "auto"; m.groove_source = "auto"; m.number = number;
end

function app = makeApp(testCase, image)
if nargin < 2, image = synthetic(); end
path = fullfile(testCase.TestData.Folder, 'input.png'); imwrite(image, path);
app = tem_gate_measure_matlab(path, 'Visible', 'off');
testCase.TestData.App = app;
end

function startVertical(testCase, app)
verifyTrue(testCase, app.setMode("vertical"));
verifyTrue(testCase, app.selectROI(referenceROI()));
end

function testSyntheticGeometryAndNoise(testCase)
for noise = [0 8]
    image = synthetic(noise); original = image;
    ring = tem_gate_measure_matlab.detectRing(image, referenceROI(), true);
    verifyNotEmpty(testCase, ring);
    verifyLessThanOrEqual(testCase, abs(tem_gate_measure_matlab.distance(ring)-60), 2);
    m = verticalMeasurement(image, 1);
    verifyLessThanOrEqual(testCase, abs(m.reference_y-67), 2);
    verifyLessThanOrEqual(testCase, abs(m.groove_y-75.5), 2);
    verifyLessThanOrEqual(testCase, abs(tem_gate_measure_matlab.distance(m)-8.5), 2);
    verifyEqual(testCase, image, original);
end
end

function testLowerUIsNotGroove(testCase)
feature = tem_gate_measure_matlab.detectGroove(synthetic(), [108 45 155 120]);
verifyNotEmpty(testCase, feature);
verifyLessThanOrEqual(testCase, abs(feature.y-75.5), 2);
verifyEmpty(testCase, tem_gate_measure_matlab.detectGroove(synthetic(), [108 95 155 120]));
end

function testLowContrastBlankTruncatedAndInvalid(testCase)
blank = uint8(255*ones(140, 200, 3));
low = uint8(100*ones(140, 200, 3)); low(1:76, 123:139, :) = 92;
verifyEmpty(testCase, tem_gate_measure_matlab.detectGroove(blank, grooveROI()));
verifyEmpty(testCase, tem_gate_measure_matlab.detectGroove(low, grooveROI()));
verifyEmpty(testCase, tem_gate_measure_matlab.detectGroove(synthetic(), [108 45 155 72]));
verifyEmpty(testCase, tem_gate_measure_matlab.detectRing(synthetic(), [45 35 94 77], true));
verifyEmpty(testCase, tem_gate_measure_matlab.detectRing(blank, referenceROI(), true));
rois = [-1 0 20 20; 0 0 4 4; 0 0 201 140; 20 20 10 10; 0 0 NaN 20];
for roi = rois.'
    verifyEmpty(testCase, tem_gate_measure_matlab.detectGroove(blank, roi.'));
end
end

function testAmbiguousTwoStageTransition(testCase)
pixels = uint8(190*ones(100, 80, 3));
pixels(1:35, 31:50, :) = 20;
pixels(36:49, 31:50, :) = 85;
pixels(50:end, 31:50, :) = 150;
verifyEmpty(testCase, tem_gate_measure_matlab.detectGroove(pixels, [15 10 65 75]));
end

function testOriginalTEMAndCoordinateConvention(testCase)
path = fullfile(fileparts(mfilename('fullpath')), 'TEM.jpg');
image = tem_gate_measure_matlab.readImage(path);
verifySize(testCase, image, [360 738 3]);
ring = tem_gate_measure_matlab.detectRing(image, [202 92 259 128], true);
groove = tem_gate_measure_matlab.detectGroove(image, [263 102 292 138]);
assertNotEmpty(testCase, ring); assertNotEmpty(testCase, groove);
verifyLessThanOrEqual(testCase, abs(max(ring.contour(:, 2))-119), 2);
verifyLessThanOrEqual(testCase, abs(groove.y-123.5), 2);
verifyLessThanOrEqual(testCase, abs(abs(groove.y-max(ring.contour(:, 2)))-4), 2);
for x = [47 139 325 415 507 597 691]
    candidate = tem_gate_measure_matlab.detectRing(image, [x-28 92 x+29 128], true);
    % Blurred regions may require manual fallback, but cannot produce out-of-ROI coordinates.
    if ~isempty(candidate)
        verifyGreaterThan(testCase, candidate.left, x-28);
        verifyLessThan(testCase, candidate.right, x+28);
        verifyGreaterThan(testCase, max(candidate.contour(:, 2)), 110);
        verifyLessThan(testCase, max(candidate.contour(:, 2)), 128);
    end
end
end

function testScaleAndMeasurementSources(testCase)
verifyEmpty(testCase, tem_gate_measure_matlab.parseScale(' '));
verifyEqual(testCase, tem_gate_measure_matlab.parseScale('0.2'), 0.2);
for value = {0, -1, Inf, NaN, 'abc', 1+1i, [1 2]}
    verifyError(testCase, @() tem_gate_measure_matlab.parseScale(value{1}), 'TEM:Scale');
end
m = verticalMeasurement(synthetic(), 1);
verifyEqual(testCase, tem_gate_measure_matlab.sourceOf(m), "auto");
m.reference_source = "manual";
verifyEqual(testCase, tem_gate_measure_matlab.sourceOf(m), "manual_corrected");
m.groove_source = "manual"; m.reference_y = 80; m.groove_y = 70;
verifyEqual(testCase, tem_gate_measure_matlab.sourceOf(m), "manual");
verifyEqual(testCase, tem_gate_measure_matlab.distance(m), 10);
m.groove_y = 80; verifyEqual(testCase, tem_gate_measure_matlab.distance(m), 0);
end

function testHighDepthIndexedAndMultiPageInput(testCase)
folder = testCase.TestData.Folder;
path = fullfile(folder, '灰階.tiff');
pixels = uint16([100 300; 500 900]); imwrite(pixels, path);
image = tem_gate_measure_matlab.readImage(path);
verifySize(testCase, image, [2 2 3]);
verifyEqual(testCase, image(1, 1, 1), uint8(0)); verifyEqual(testCase, image(2, 2, 1), uint8(255));
imwrite(pixels, path, 'WriteMode', 'append');
verifyError(testCase, @() tem_gate_measure_matlab.readImage(path), 'TEM:MultiPage');
path = fullfile(folder, '常數.tiff'); imwrite(uint16(55*ones(7, 8)), path);
verifyEqual(testCase, tem_gate_measure_matlab.readImage(path), zeros(7, 8, 3, 'uint8'));
path = fullfile(folder, 'indexed.png'); imwrite(uint8([0 1; 1 0]), [1 0 0; 0 1 0], path);
image = tem_gate_measure_matlab.readImage(path);
verifyEqual(testCase, reshape(image(1, 1, :), 1, []), uint8([255 0 0]));
end

function testExifOrientation(testCase)
gray = uint8([1 3 5; 2 4 6]);
verifyEqual(testCase, tem_gate_measure_matlab.orientImage(gray, 6), uint8([2 1; 4 3; 6 5]));
verifyEqual(testCase, tem_gate_measure_matlab.orientImage(gray, 5), uint8([1 2; 3 4; 5 6]));
verifyEqual(testCase, tem_gate_measure_matlab.orientImage(gray, 7), uint8([6 5; 4 3; 2 1]));
path = fullfile(testCase.TestData.Folder, 'oriented.tiff');
tiff = Tiff(path, 'w');
cleanup = onCleanup(@() tiff.close());
tiff.setTag(struct('ImageLength', 2, 'ImageWidth', 3, 'Photometric', Tiff.Photometric.MinIsBlack, ...
    'BitsPerSample', 8, 'SamplesPerPixel', 1, 'RowsPerStrip', 2, ...
    'PlanarConfiguration', Tiff.PlanarConfiguration.Chunky, 'Orientation', Tiff.Orientation.RightTop));
tiff.write(gray); clear cleanup;
image = tem_gate_measure_matlab.readImage(path);
verifyEqual(testCase, image(:, :, 1), uint8([2 1; 4 3; 6 5]));
end

function testMixedCsvPngUnicodeCollisionAndNoScale(testCase)
image = synthetic(); original = image;
h = tem_gate_measure_matlab.detectRing(image, referenceROI(), true); h.number = 1;
v = verticalMeasurement(image, 2);
[csvPath, pngPath] = tem_gate_measure_matlab.exportResults(image, '測試.png', [h v], testCase.TestData.Folder, .2);
fid = fopen(csvPath, 'r'); bytes = fread(fid, Inf, '*uint8'); fclose(fid);
verifyEqual(testCase, bytes(1:3).', uint8([239 187 191]));
csv = readcell(csvPath, 'Encoding', 'UTF-8', 'Delimiter', ',');
verifyEqual(testCase, csv(1, :), tem_gate_measure_matlab.csvHeaders());
verifyEqual(testCase, csv{2, 1}, '測試.png');
verifyEqual(testCase, csv{2, 14}, 'horizontal_width');
verifyEqual(testCase, csv{3, 14}, 'vertical_distance');
verifyEqual(testCase, csv{3, 15}, v.reference_y);
verifyEqual(testCase, csv{3, 16}, v.groove_y);
verifyEqual(testCase, csv{3, 25}, tem_gate_measure_matlab.distance(v));
verifyEqual(testCase, csv{3, 26}, tem_gate_measure_matlab.distance(v)*.2, 'AbsTol', 1e-10);
for k = [3:10 13], verifyTrue(testCase, ismissing(csv{3, k})); end
annotation = imread(pngPath); verifySize(testCase, annotation, size(image));
% A red baseline must remain near its image-coordinate location after export.
area = annotation(round(v.groove_y)+(-1:3), 110:140, :);
verifyTrue(testCase, any(area(:, :, 1) > area(:, :, 2)+40, 'all'));
[second, ~] = tem_gate_measure_matlab.exportResults(image, '測試.png', v, testCase.TestData.Folder);
verifyNotEqual(testCase, second, csvPath);
fid = fopen(csvPath, 'r'); unchanged = fread(fid, Inf, '*uint8'); fclose(fid);
verifyEqual(testCase, unchanged, bytes);
rows = readcell(second, 'Encoding', 'UTF-8', 'Delimiter', ',');
verifyTrue(testCase, ismissing(rows{2, 26}));
verifyEqual(testCase, image, original);
end

function testIncompleteExportProducesNoFiles(testCase)
m = tem_gate_measure_matlab.newMeasurement("vertical_distance");
verifyError(testCase, @() tem_gate_measure_matlab.exportResults(synthetic(), 'x.png', m, testCase.TestData.Folder), 'TEM:Incomplete');
verifyEmpty(testCase, dir(fullfile(testCase.TestData.Folder, '*.csv')));
m = verticalMeasurement(synthetic(), 0);
verifyError(testCase, @() tem_gate_measure_matlab.exportResults(synthetic(), 'x.png', m, testCase.TestData.Folder), 'TEM:Incomplete');
end

function testGuiVerticalStepsModeGuardAndTransforms(testCase)
app = makeApp(testCase); startVertical(testCase, app);
verifyEqual(testCase, app.Target, "groove");
verifyFalse(testCase, app.confirmMeasurement());
verifyFalse(testCase, app.setMode("horizontal"));
verifyEqual(testCase, app.Controls.Mode.Enable, matlab.lang.OnOffSwitchState.off);
verifyTrue(testCase, app.selectROI(grooveROI()));
before = app.Pending;
app.zoomAt([130 75], 2); app.panView([10 -7]); app.fitView();
verifyEqual(testCase, app.Pending, before);
app.setScale('0.2'); verifyTrue(testCase, app.confirmMeasurement());
verifyEqual(testCase, app.Table.Data{1, 3}, sprintf('%.2f', tem_gate_measure_matlab.distance(before)*.2));
verifyEqual(testCase, app.Table.Data{1, 5}, '垂直距離');
verifyTrue(testCase, app.setMode("horizontal"));
app.deleteMeasurements(1); verifyEmpty(testCase, app.Measurements);
end

function testGuiCorrectionsReframeCancelAndZeroDistance(testCase)
app = makeApp(testCase); startVertical(testCase, app); app.selectROI(grooveROI());
app.adjustHeight("reference", 65.25); app.adjustHeight("groove", 500);
verifyEqual(testCase, app.Pending.reference_y, 65.25);
verifyEqual(testCase, app.Pending.groove_y, 91);
app.startManual("groove"); verifyFalse(testCase, app.confirmMeasurement());
verifyFalse(testCase, app.pickPoint([0 0])); verifyTrue(testCase, app.pickPoint([130 75.5]));
verifyEqual(testCase, tem_gate_measure_matlab.distance(app.Pending), 10.25);
app.reselect("reference"); verifyFalse(testCase, app.confirmMeasurement()); app.selectROI(referenceROI());
verifyEqual(testCase, app.Pending.reference_source, "auto");
verifyEqual(testCase, app.Pending.groove_source, "manual_corrected");
app.startManual("groove"); app.pickPoint([130 app.Pending.reference_y]);
verifyEqual(testCase, tem_gate_measure_matlab.distance(app.Pending), 0);
verifyTrue(testCase, app.confirmMeasurement());
app.selectROI(referenceROI()); app.cancelPending();
verifyEmpty(testCase, app.Pending); verifyEqual(testCase, app.Target, "reference");
verifyEqual(testCase, app.ManualTarget, "");
end

function testGuiFailedDetectionManualAndReframe(testCase)
app = makeApp(testCase, uint8(255*ones(140, 200, 3)));
startVertical(testCase, app);
verifyEqual(testCase, app.ManualTarget, "reference");
app.reselect("groove"); verifyEqual(testCase, app.ManualTarget, "reference");
app.pickPoint([50 67]); app.selectROI(grooveROI());
verifyEqual(testCase, app.ManualTarget, "groove"); verifyFalse(testCase, app.confirmMeasurement());
app.pickPoint([130 75.5]); verifyTrue(testCase, app.confirmMeasurement());
verifyEqual(testCase, tem_gate_measure_matlab.sourceOf(app.Measurements(1)), "manual");
verifyEqual(testCase, tem_gate_measure_matlab.distance(app.Measurements(1)), 8.5);
end

function testGuiTruncatedGrooveCanBeReframed(testCase)
app = makeApp(testCase); startVertical(testCase, app);
app.selectROI([108 45 155 72]); verifyEqual(testCase, app.ManualTarget, "groove");
app.reselect("groove"); app.selectROI(grooveROI());
verifyTrue(testCase, app.confirmMeasurement());
verifyEqual(testCase, tem_gate_measure_matlab.sourceOf(app.Measurements(1)), "auto");
end

function testGuiHorizontalCorrectionAndMonotonicIDs(testCase)
app = makeApp(testCase); app.selectROI(referenceROI());
app.startManual(); app.pickPoint([25 55]); verifyFalse(testCase, app.confirmMeasurement());
app.pickPoint([85 55]); app.adjustEdge("left", 30);
verifyEqual(testCase, tem_gate_measure_matlab.distance(app.Pending), 55);
verifyTrue(testCase, app.confirmMeasurement()); app.deleteMeasurements(1);
startVertical(testCase, app); app.selectROI(grooveROI()); app.confirmMeasurement();
verifyEqual(testCase, app.Measurements(1).number, 2);
end

function testGuiExportExcludesPendingAndNewImageResets(testCase)
app = makeApp(testCase); startVertical(testCase, app); app.selectROI(grooveROI()); app.confirmMeasurement();
app.selectROI(referenceROI()); app.setScale('0.1');
[path, ~] = app.exportConfirmed(testCase.TestData.Folder);
rows = readcell(path, 'Encoding', 'UTF-8', 'Delimiter', ','); verifyEqual(testCase, size(rows, 1), 2);
verifyNotEmpty(testCase, app.Pending); app.cancelPending();
app.loadImage(fullfile(testCase.TestData.Folder, 'input.png'));
verifyEmpty(testCase, app.Measurements); verifyEmpty(testCase, app.Scale);
verifyEmpty(testCase, app.Pending); verifyEqual(testCase, app.Target, "reference");
end

function testGuiFixedStatusRowAndRendering(testCase)
app = makeApp(testCase); startVertical(testCase, app); app.selectROI(grooveROI());
drawnow;
snapshot = fullfile(testCase.TestData.Folder, 'app.png');
exportapp(app.Figure, snapshot); % Force the hidden UI's layout/rendering to complete.
verifyTrue(testCase, isfile(snapshot));
verifyGreaterThan(testCase, app.Controls.Status.Position(4), 30);
verifyGreaterThan(testCase, app.Axes.Position(4), 150);
verifyGreaterThan(testCase, app.Table.Position(4), 50);
verifyNotEmpty(testCase, findall(app.Axes, 'Tag', 'TEMOverlay'));
verifyNotEmpty(testCase, app.Controls.Help.Value);
verifyEqual(testCase, app.Figure.Visible, matlab.lang.OnOffSwitchState.off);
end
