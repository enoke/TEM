classdef tem_gate_measure_matlab < handle
    % TEM ring width and A-to-B vertical distance, MATLAB R2025b + IPT.
    %   tem_gate_measure_matlab
    %   app = tem_gate_measure_matlab("TEM.jpg")
    % All stored/displayed coordinates are ZERO-BASED image coordinates.
    % ROI = [left top rightExclusive bottomExclusive], NOT [x y width height].

    properties (SetAccess = private)
        Figure
        Axes
        Table
        Controls = struct()
        Image = []
        ImagePath = ""
        Measurements = struct([])
        Pending = []
        Mode = "horizontal"
        Target = "reference"
        ManualTarget = ""
        Scale = []
        Dirty = false
        Status = ""
    end
    properties (Access = private)
        NextID = 1
        ManualPoints = []
        Drag = []
        SelectedRows = []
        ImageHandle
    end

    methods
        function app = tem_gate_measure_matlab(imagePath, varargin)
            if nargin < 1, imagePath = ""; end
            parser = inputParser;
            addParameter(parser, 'Visible', 'on', @(s) any(strcmp(s, {'on','off'})));
            parse(parser, varargin{:});
            if isMATLABReleaseOlderThan('R2025b')
                error('TEM:Version', '此版本需要 MATLAB R2025b 或更新版本。');
            end
            if exist('adapthisteq', 'file') ~= 2 || ~license('test', 'image_toolbox')
                error('TEM:Toolbox', '需要已安裝且授權可用的 Image Processing Toolbox。');
            end
            try
                app.buildUI();
                app.Figure.UserData = app;
                if strlength(string(imagePath)) > 0, app.loadImage(imagePath); end
                app.Figure.Visible = parser.Results.Visible;
                app.setStatus(app.selectionPrompt());
            catch exception
                delete(app);
                rethrow(exception);
            end
        end

        function delete(app)
            if ~isempty(app.Figure) && isgraphics(app.Figure)
                app.Figure.UserData = [];
                delete(app.Figure);
            end
        end

        function loaded = loadImage(app, path)
            loaded = false;
            if ~app.canDiscard(), return; end
            pixels = tem_gate_measure_matlab.readImage(path);
            app.Image = pixels; app.ImagePath = string(path);
            app.Measurements = struct([]); app.NextID = 1; app.SelectedRows = [];
            app.resetPending(); app.Scale = []; app.Controls.Scale.Value = ''; app.Dirty = false;
            app.ImageHandle = tem_gate_measure_matlab.showImage(app.Axes, pixels);
            [~, name, ext] = fileparts(path);
            app.Figure.Name = char("TEM gate MATLAB — "+string(name)+string(ext));
            app.fitView(); app.refresh(); app.setStatus(app.selectionPrompt()+" 換算比例已清除。");
            loaded = true;
        end

        function changed = setMode(app, mode)
            mode = string(validatestring(mode, {'horizontal','vertical'}));
            changed = false;
            if ~isempty(app.Pending) || ~isempty(app.Drag)
                app.Controls.Mode.Value = char(app.Mode);
                app.setStatus("請先確認或取消目前量測，再切換模式。");
                return;
            end
            app.Mode = mode; app.resetPending();
            app.refresh(); app.setStatus(app.selectionPrompt()); changed = true;
        end

        function accepted = selectROI(app, roi)
            accepted = false;
            if isempty(app.Image) || ~tem_gate_measure_matlab.validROI(app.Image, roi)
                app.setStatus("請在圖內框選至少 7 × 7 pixel 的範圍。"); return;
            end
            if app.Mode == "horizontal"
                if ~isempty(app.Pending)
                    app.setStatus("請先確認或取消目前量測。"); return;
                end
                app.Pending = tem_gate_measure_matlab.detectRing(app.Image, roi);
                if isempty(app.Pending)
                    app.Pending = tem_gate_measure_matlab.newMeasurement("horizontal_width");
                    app.Pending.roi = roi; app.Pending.left = roi(1); app.Pending.right = roi(3)-1;
                    app.ManualTarget = "horizontal"; app.ManualPoints = [];
                end
            elseif app.Target == "reference"
                if isempty(app.Pending), app.Pending = tem_gate_measure_matlab.newMeasurement("vertical_distance"); end
                m = tem_gate_measure_matlab.detectRing(app.Image, roi, true);
                app.Pending.reference_roi = roi; app.Pending.reference_y = NaN;
                app.Pending.reference_contour = []; app.Pending.reference_source = "unresolved";
                if ~isempty(m)
                    app.Pending.reference_y = max(m.contour(:, 2));
                    app.Pending.reference_contour = m.contour; app.Pending.reference_source = "auto";
                end
                app.advanceVertical();
            elseif app.Target == "groove" && ~isempty(app.Pending)
                m = tem_gate_measure_matlab.detectGroove(app.Image, roi);
                app.Pending.groove_roi = roi; app.Pending.groove_y = NaN;
                app.Pending.groove_contour = []; app.Pending.groove_source = "unresolved";
                if ~isempty(m)
                    app.Pending.groove_y = m.y; app.Pending.groove_contour = m.contour;
                    app.Pending.groove_source = "auto";
                end
                app.advanceVertical();
            else
                app.setStatus("請先確認或取消目前量測，或使用重框按鈕。"); return;
            end
            app.refresh(); app.previewStatus(); accepted = true;
        end

        function reselect(app, target)
            target = string(validatestring(target, {'reference','groove'}));
            if app.Mode ~= "vertical", return; end
            if target == "groove" && (isempty(app.Pending) || ~isfinite(app.Pending.reference_y))
                app.setStatus("請先定位橢圓底緣 A。"); return;
            end
            app.Target = target; app.ManualTarget = ""; app.Drag = [];
            app.refresh(); app.previewStatus();
        end

        function startManual(app, target)
            if nargin < 2, target = "reference"; end
            if isempty(app.Pending), app.setStatus("請先框選要量測的區域。"); return; end
            if app.Mode == "horizontal"
                app.ManualTarget = "horizontal"; app.ManualPoints = [];
            else
                target = string(validatestring(target, {'reference','groove'}));
                if isempty(app.Pending.(target+"_roi"))
                    app.setStatus("請先框選對應區域，再手動指定高度。"); return;
                end
                app.ManualTarget = target; app.Target = "";
            end
            app.Drag = []; app.previewStatus(); app.refresh();
        end

        function accepted = pickPoint(app, point)
            accepted = false;
            if isempty(app.Pending) || app.ManualTarget == "", return; end
            target = app.ManualTarget;
            if target == "horizontal", roi = app.Pending.roi; else, roi = app.Pending.(target+"_roi"); end
            if ~tem_gate_measure_matlab.insideROI(point, roi)
                app.setStatus("請在對應的黃色框內點選。"); return;
            end
            if target == "horizontal"
                app.ManualPoints(end+1) = point(1);
                if numel(app.ManualPoints) == 2
                    edges = sort(app.ManualPoints);
                    if diff(edges) < 0.01
                        app.ManualPoints = []; app.setStatus("兩側不能相同，請重新點選。"); return;
                    end
                    app.Pending.left = edges(1); app.Pending.right = edges(2);
                    app.Pending.source = tem_gate_measure_matlab.manualSource(app.Pending.contour);
                    app.ManualTarget = ""; app.ManualPoints = [];
                end
            else
                app.adjustHeight(target, point(2));
                app.advanceVertical();
            end
            app.refresh(); app.previewStatus(); accepted = true;
        end

        function adjustHeight(app, target, y)
            target = string(validatestring(target, {'reference','groove'}));
            validateattributes(y, {'numeric'}, {'real','finite','scalar'});
            if isempty(app.Pending) || app.Pending.kind ~= "vertical_distance", return; end
            roi = app.Pending.(target+"_roi");
            if isempty(roi), return; end
            app.Pending.(target+"_y") = max(roi(2), min(roi(4)-1, y));
            app.Pending.(target+"_source") = tem_gate_measure_matlab.manualSource(app.Pending.(target+"_contour"));
            app.refresh(); app.previewStatus();
        end

        function adjustEdge(app, edge, x)
            edge = string(validatestring(edge, {'left','right'}));
            validateattributes(x, {'numeric'}, {'real','finite','scalar'});
            if isempty(app.Pending) || app.Pending.kind ~= "horizontal_width", return; end
            m = app.Pending;
            if edge == "left", m.left = max(m.roi(1), min(m.right-0.01, x));
            else, m.right = min(m.roi(3)-1, max(m.left+0.01, x));
            end
            m.source = tem_gate_measure_matlab.manualSource(m.contour);
            app.Pending = m; app.refresh(); app.previewStatus();
        end

        function confirmed = confirmMeasurement(app)
            confirmed = false;
            if ~isempty(app.Drag) || app.ManualTarget ~= "" || ...
                    (app.Mode == "vertical" && app.Target ~= "") || ...
                    ~tem_gate_measure_matlab.isComplete(app.Pending)
                app.setStatus("請先完成定位及目前操作，再確認量測。"); return;
            end
            app.Pending.number = app.NextID; app.NextID = app.NextID+1;
            app.Pending.source = tem_gate_measure_matlab.sourceOf(app.Pending);
            if isempty(app.Measurements), app.Measurements = app.Pending;
            else, app.Measurements(end+1) = app.Pending;
            end
            app.resetPending(); app.Dirty = true; app.refresh();
            app.setStatus("已加入量測清單。"+app.selectionPrompt()); confirmed = true;
        end

        function cancelPending(app)
            app.resetPending(); app.refresh(); app.setStatus("已取消整筆待確認量測。"+app.selectionPrompt());
        end

        function deleteMeasurements(app, ids)
            if isempty(app.Measurements), return; end
            remove = ismember([app.Measurements.number], ids);
            if any(remove)
                app.Measurements(remove) = []; app.Dirty = true; app.SelectedRows = []; app.refresh();
            end
        end

        function setScale(app, value)
            app.Scale = tem_gate_measure_matlab.parseScale(value);
            if isempty(app.Scale), app.Controls.Scale.Value = '';
            else, app.Controls.Scale.Value = sprintf('%.17g', app.Scale);
            end
            if ~isempty(app.Measurements), app.Dirty = true; end
            app.refresh();
            if isempty(app.Pending), app.setStatus("換算比例已更新；留白時使用 pixel。");
            else, app.previewStatus();
            end
        end

        function [csvPath, pngPath] = exportConfirmed(app, folder)
            scale = tem_gate_measure_matlab.parseScale(app.Controls.Scale.Value);
            [csvPath, pngPath] = tem_gate_measure_matlab.exportResults(app.Image, app.ImagePath, app.Measurements, folder, scale);
            app.Dirty = false;
            app.setStatus("已匯出已確認資料："+string(csvPath)+" 與 PNG。");
        end

        function fitView(app)
            if isempty(app.Image), return; end
            [h, w, ~] = size(app.Image);
            app.Axes.XLim = [-0.5-w*0.025 w-0.5+w*0.025];
            app.Axes.YLim = [-0.5-h*0.025 h-0.5+h*0.025];
        end

        function zoomAt(app, point, factor)
            if isempty(app.Image) || ~isempty(app.Drag), return; end
            validateattributes(factor, {'numeric'}, {'positive','finite','scalar'});
            oldX = app.Axes.XLim; oldY = app.Axes.YLim;
            newSpan = max(size(app.Image, 2)/30, min(size(app.Image, 2)*100, diff(oldX)/factor));
            ratio = newSpan/diff(oldX);
            app.Axes.XLim = point(1)+(oldX-point(1))*ratio;
            app.Axes.YLim = point(2)+(oldY-point(2))*ratio;
        end

        function panView(app, delta)
            if isempty(app.Image), return; end
            app.Axes.XLim = app.Axes.XLim+delta(1);
            app.Axes.YLim = app.Axes.YLim+delta(2);
        end
    end

    methods (Static)
        function image = readImage(path)
            info = imfinfo(path);
            if numel(info) ~= 1
                error('TEM:MultiPage', '不支援多頁影像，請先另存需要量測的單張圖片。');
            end
            [pixels, map] = imread(path);
            if any(~isfinite(double(pixels(:))))
                error('TEM:NonFiniteImage', '圖片包含非有限像素值。');
            end
            if ~isempty(map)
                image = im2uint8(ind2rgb(pixels, map));
            else
                if ismatrix(pixels) && ~isa(pixels, 'uint8') && ~islogical(pixels)
                    pixels = double(pixels);
                    lo = min(pixels(:)); hi = max(pixels(:));
                    if hi > lo
                        pixels = uint8(floor(((pixels-lo)/(hi-lo))*255));
                    else
                        pixels = zeros(size(pixels), 'uint8');
                    end
                else
                    pixels = im2uint8(pixels);
                end
                if ismatrix(pixels)
                    image = repmat(pixels, 1, 1, 3);
                else
                    image = pixels(:, :, 1:3);
                end
            end
            orientation = 1;
            if isfield(info, 'Orientation')
                orientation = info.Orientation;
            elseif isfield(info, 'DigitalCamera') && isfield(info.DigitalCamera, 'Orientation')
                orientation = info.DigitalCamera.Orientation;
            end
            image = tem_gate_measure_matlab.orientImage(image, orientation);
        end

        function image = orientImage(image, orientation)
            switch orientation
                case 2, image = fliplr(image);
                case 3, image = rot90(image, 2);
                case 4, image = flipud(image);
                case 5, image = permute(image, [2 1 3]);
                case 6, image = rot90(image, -1);
                case 7, image = rot90(permute(image, [2 1 3]), 2);
                case 8, image = rot90(image, 1);
            end
        end

        function valid = validROI(image, roi)
            valid = isnumeric(roi) && isequal(size(roi), [1 4]) && ...
                all(isfinite(roi)) && all(roi == floor(roi));
            if ~valid, return; end
            valid = roi(1) >= 0 && roi(2) >= 0 && roi(3) <= size(image, 2) && ...
                roi(4) <= size(image, 1) && min(roi(3:4)-roi(1:2)) >= 7;
        end

        function m = newMeasurement(kind)
            % Common fields allow horizontal and vertical records in one struct array.
            m = struct('kind', string(kind), 'number', 0, 'roi', [], ...
                'left', NaN, 'right', NaN, 'contour', [], 'source', "unresolved", ...
                'reference_roi', [], 'groove_roi', [], 'reference_y', NaN, 'groove_y', NaN, ...
                'reference_source', "unresolved", 'groove_source', "unresolved", ...
                'reference_contour', [], 'groove_contour', []);
        end

        function m = detectRing(image, roi, fallback)
            if nargin < 3, fallback = false; end
            m = [];
            if ~tem_gate_measure_matlab.validROI(image, roi), return; end
            gray = tem_gate_measure_matlab.grayROI(image, roi);
            if double(max(gray(:)))-double(min(gray(:))) < 5, return; end
            gray = uint8(tem_gate_measure_matlab.blurReflect(double(gray), [1 2 1]/4));
            % MATLAB ClipLimit is normalized to [0,1]; OpenCV's value 2 is not valid here.
            enhanced = adapthisteq(gray, 'NumTiles', [4 4], 'ClipLimit', 0.01, ...
                'NBins', 256, 'Distribution', 'uniform');
            passes = {enhanced}; closeMask = true;
            if fallback
                passes = {enhanced, enhanced, gray}; closeMask = [true false false];
            end
            for k = 1:numel(passes)
                pixels = passes{k};
                mask = pixels <= floor(255*graythresh(pixels));
                if closeMask(k), mask = imclose(mask, true(3)); end
                boundaries = bwboundaries(mask, 8, 'noholes');
                best = []; bestArea = 0;
                [h, w] = size(mask);
                for j = 1:numel(boundaries)
                    contour = double(boundaries{j}(:, [2 1]))-1;
                    if any(contour(:, 1) <= 0 | contour(:, 1) >= w-1 | ...
                           contour(:, 2) <= 0 | contour(:, 2) >= h-1)
                        continue;
                    end
                    area = polyarea(contour(:, 1), contour(:, 2));
                    if area < 8 || ~inpolygon((w-1)/2, (h-1)/2, contour(:, 1), contour(:, 2))
                        continue;
                    end
                    if area > bestArea, best = contour; bestArea = area; end
                end
                if ~isempty(best)
                    best = best + roi(1:2);
                    m = tem_gate_measure_matlab.newMeasurement("horizontal_width");
                    m.roi = roi; m.left = min(best(:, 1)); m.right = max(best(:, 1));
                    m.source = "auto"; m.contour = best;
                    return;
                end
            end
        end

        function result = detectGroove(image, roi)
            % B is the end of the top-connected dark shaft, NOT the lower U-shaped line.
            result = [];
            if ~tem_gate_measure_matlab.validROI(image, roi), return; end
            gray = tem_gate_measure_matlab.grayROI(image, roi);
            gray = uint8(tem_gate_measure_matlab.blurReflect(double(gray), [1 2 1]/4));
            q = tem_gate_measure_matlab.percentile(double(gray(:)), [10 90]);
            if diff(q) < 15, return; end
            mask = gray <= floor(255*graythresh(gray));
            [labels, count] = bwlabel(mask, 8);
            [h, w] = size(gray);
            ids = unique(labels(1, floor(w/3)+1:w-floor(w/3)));
            area = accumarray(labels(:)+1, 1, [count+1 1]);
            ids = ids(ids > 0);
            ids = ids(area(ids+1) >= 8);
            if numel(ids) ~= 1, return; end
            component = labels == ids(1);
            if any(component(end, :)), return; end
            [~, topX] = find(component(1:max(2, floor(h/4)), :));
            if numel(topX) < 3, return; end
            q = tem_gate_measure_matlab.percentile(double(topX)-1, [25 75]);
            left = floor(q(1)); right = ceil(q(2))+1;
            if right-left < 3, return; end
            columns = left+1:right;
            coverage = mean(component(:, columns), 2);
            if coverage(1) < 0.5, return; end
            exitY = [];
            for y = 2:h-3  % y is zero-based throughout the detector.
                if all(coverage(y+1:y+2) < 0.5), exitY = y; break; end
            end
            if isempty(exitY), return; end
            profile = mean(double(gray(:, columns)), 2);
            profile = tem_gate_measure_matlab.blurColumn(profile, [1 4 6 4 1]/16);
            derivative = gradient(profile);
            stop = min(h-2, exitY + max(3, min(6, floor(h/8))) + 1);
            if stop <= 2, return; end
            [~, at] = max(derivative(3:stop));
            peak = 2+at-1;
            for y = 2:stop-1
                if abs(y-peak) >= 6 && derivative(y+1) >= 0.85*derivative(peak+1) && ...
                        derivative(y+1) >= derivative(y) && derivative(y+1) > derivative(y+2)
                    return;
                end
            end
            before = mean(double(gray(max(0, peak-3)+1:peak, columns)), 1);
            after = mean(double(gray(peak+2:min(h, peak+4), columns)), 1);
            if derivative(peak+1) < 3 || mean(after-before) < 15 || mean(after-before >= 10) < 0.6
                return;
            end
            boundaries = bwboundaries(component, 8, 'noholes');
            [~, at] = max(cellfun(@(b) size(b, 1), boundaries));
            contour = double(boundaries{at}(:, [2 1]))-1+roi(1:2);
            result = struct('y', roi(2)+peak, 'contour', contour);
        end

        function scale = parseScale(value)
            scale = [];
            if isempty(value) || (ischar(value) || isstring(value)) && strlength(strtrim(string(value))) == 0
                return;
            end
            if ischar(value) || isstring(value), value = str2double(value); end
            if ~isnumeric(value) || ~isscalar(value) || ~isreal(value) || ~isfinite(value) || value <= 0
                error('TEM:Scale', 'nm/pixel 必須為大於零的有限數字，或留白。');
            end
            scale = double(value);
        end

        function complete = isComplete(m)
            complete = false;
            if isempty(m), return; end
            if m.kind == "vertical_distance"
                complete = ~isempty(m.reference_roi) && ~isempty(m.groove_roi) && ...
                    isfinite(m.reference_y) && isfinite(m.groove_y) && ...
                    m.reference_source ~= "unresolved" && m.groove_source ~= "unresolved";
            else
                complete = ~isempty(m.roi) && isfinite(m.left) && isfinite(m.right) && ...
                    m.right > m.left && m.source ~= "unresolved";
            end
        end

        function value = distance(m)
            value = NaN;
            if ~tem_gate_measure_matlab.isComplete(m), return; end
            if m.kind == "vertical_distance"
                value = abs(m.groove_y-m.reference_y);
            else
                value = m.right-m.left;
            end
        end

        function source = sourceOf(m)
            source = m.source;
            if m.kind ~= "vertical_distance", return; end
            source = "unresolved";
            if ~tem_gate_measure_matlab.isComplete(m), return; end
            sources = [m.reference_source m.groove_source];
            if all(sources == "auto"), source = "auto";
            elseif all(sources == "manual"), source = "manual";
            else, source = "manual_corrected";
            end
        end

        function [csvPath, pngPath] = exportResults(image, imagePath, measurements, folder, scale)
            if nargin < 5, scale = []; end
            scale = tem_gate_measure_matlab.parseScale(scale);
            if isempty(measurements) || any(~arrayfun(@tem_gate_measure_matlab.isComplete, measurements)) || ...
                    any([measurements.number] <= 0)
                error('TEM:Incomplete', '請先確認至少一筆完整量測；待確認項目不能匯出。');
            end
            if ~isfolder(folder), error('TEM:ExportFolder', '匯出資料夾不存在。'); end
            [~, stem, ext] = fileparts(imagePath);
            [csvPath, pngPath] = tem_gate_measure_matlab.reserveOutput(folder, stem);
            try
                rows = repmat({''}, numel(measurements), 28);
                for k = 1:numel(measurements)
                    m = measurements(k); d = tem_gate_measure_matlab.distance(m);
                    nm = ''; unit = '';
                    if ~isempty(scale), nm = d*scale; unit = scale; end
                    rows(k, [1 2 11 12 14 25 26]) = {char(string(stem)+string(ext)), m.number, ...
                        char(tem_gate_measure_matlab.sourceOf(m)), unit, char(m.kind), d, nm};
                    if m.kind == "horizontal_width"
                        rows(k, 3:10) = num2cell([m.roi m.left m.right (m.roi(2)+m.roi(4)-1)/2 d]);
                        rows{k, 13} = nm;
                    else
                        rows(k, 15:24) = num2cell([m.reference_y m.groove_y m.reference_roi m.groove_roi]);
                        rows(k, 27:28) = {char(m.reference_source), char(m.groove_source)};
                    end
                end
                tem_gate_measure_matlab.writeCSV(csvPath, [tem_gate_measure_matlab.csvHeaders(); rows]);
                tem_gate_measure_matlab.exportPNG(image, measurements, scale, pngPath);
            catch exception
                delete(csvPath); delete(pngPath);  % Only files atomically reserved by this call.
                rethrow(exception);
            end
        end

        function names = csvHeaders()
            names = {'image','id','roi_left','roi_top','roi_right_exclusive','roi_bottom_exclusive', ...
                'left_x','right_x','line_y','width_pixel','source','nm_per_pixel','width_nm', ...
                'measurement_type','reference_y','groove_y','reference_roi_left','reference_roi_top', ...
                'reference_roi_right_exclusive','reference_roi_bottom_exclusive','groove_roi_left', ...
                'groove_roi_top','groove_roi_right_exclusive','groove_roi_bottom_exclusive', ...
                'distance_pixel','distance_nm','reference_source','groove_source'};
        end
    end

    methods (Access = private)
        function buildUI(app)
            app.Figure = uifigure('Name', 'TEM gate MATLAB 水平／垂直量測', ...
                'Position', [100 100 1200 820], 'Visible', 'off', ...
                'CloseRequestFcn', @(~,~) app.requestClose());
            root = uigridlayout(app.Figure, [4 1]);
            root.RowHeight = {40, 38, '1x', 64}; root.Padding = [6 6 6 6];
            bar = uigridlayout(root, [1 8]); bar.Layout.Row = 1;
            bar.ColumnWidth = {90, 90, 90, 90, 75, 120, 110, '1x'}; bar.Padding = [0 0 0 0];
            uibutton(bar, 'Text', '開啟圖片', 'ButtonPushedFcn', @(~,~) app.openDialog());
            uibutton(bar, 'Text', '符合視窗', 'ButtonPushedFcn', @(~,~) app.fitView());
            app.Controls.Confirm = uibutton(bar, 'Text', '確認量測', 'ButtonPushedFcn', @(~,~) app.confirmMeasurement());
            uibutton(bar, 'Text', '取消整筆', 'ButtonPushedFcn', @(~,~) app.cancelPending());
            uibutton(bar, 'Text', '匯出', 'ButtonPushedFcn', @(~,~) app.exportDialog());
            uilabel(bar, 'Text', 'nm/pixel（選填）');
            app.Controls.Scale = uieditfield(bar, 'text', 'ValueChangedFcn', @(~,~) app.scaleEdited());
            modes = uigridlayout(root, [1 7]); modes.Layout.Row = 2;
            modes.ColumnWidth = {80, 130, 140, 140, 120, 120, '1x'}; modes.Padding = [0 0 0 0];
            uilabel(modes, 'Text', '量測模式');
            app.Controls.Mode = uidropdown(modes, 'Items', {'水平寬度','垂直距離'}, ...
                'ItemsData', {'horizontal','vertical'}, 'Value', 'horizontal', ...
                'ValueChangedFcn', @(s,~) app.setMode(s.Value));
            app.Controls.Manual = uibutton(modes, 'Text', '手動指定兩邊', 'ButtonPushedFcn', @(~,~) app.startManual());
            app.Controls.ManualGroove = uibutton(modes, 'Text', '手動凹槽底端', 'ButtonPushedFcn', @(~,~) app.startManual("groove"));
            app.Controls.ReselectReference = uibutton(modes, 'Text', '重框橢圓', 'ButtonPushedFcn', @(~,~) app.reselect("reference"));
            app.Controls.ReselectGroove = uibutton(modes, 'Text', '重框凹槽', 'ButtonPushedFcn', @(~,~) app.reselect("groove"));
            body = uigridlayout(root, [1 2]); body.Layout.Row = 3;
            body.ColumnWidth = {'1x', 350}; body.Padding = [0 0 0 0];
            app.Axes = uiaxes(body); app.Axes.Layout.Column = 1;
            app.Axes.Visible = 'off'; app.Axes.Color = [0.14 0.14 0.14];
            app.Axes.Toolbar.Visible = 'off'; disableDefaultInteractivity(app.Axes);
            panel = uigridlayout(body, [4 1]); panel.Layout.Column = 2;
            panel.RowHeight = {24, '1x', 34, 260}; panel.Padding = [0 0 0 0];
            uilabel(panel, 'Text', '已確認量測（匯出只包含此清單）');
            app.Table = uitable(panel, 'Data', cell(0, 5), ...
                'ColumnName', {'編號','pixel','nm','來源','類型'}, ...
                'ColumnWidth', {40,65,65,75,80}, 'RowName', {}, ...
                'ColumnEditable', false(1, 5), 'CellSelectionCallback', @(~,e) app.tableSelected(e));
            uibutton(panel, 'Text', '刪除選取量測', 'ButtonPushedFcn', @(~,~) app.deleteSelected());
            app.Controls.Help = uitextarea(panel, 'Editable', 'off');
            app.Controls.Status = uilabel(root, 'WordWrap', 'on', 'FontSize', 13);
            app.Controls.Status.Layout.Row = 4;
            app.Figure.WindowButtonDownFcn = @(~,~) app.pointerDown();
            app.Figure.WindowButtonMotionFcn = @(~,~) app.pointerMove();
            app.Figure.WindowButtonUpFcn = @(~,~) app.pointerUp();
            app.Figure.WindowScrollWheelFcn = @(~,e) app.scrolled(e);
            app.Figure.WindowKeyPressFcn = @(~,e) app.keyPressed(e);
            app.refresh();
        end

        function refresh(app)
            if isempty(app.Figure) || ~isgraphics(app.Figure), return; end
            vertical = app.Mode == "vertical";
            app.Controls.Mode.Value = char(app.Mode);
            app.Controls.Mode.Enable = tem_gate_measure_matlab.onOff(isempty(app.Pending) && isempty(app.Drag));
            app.Controls.Confirm.Enable = tem_gate_measure_matlab.onOff(tem_gate_measure_matlab.isComplete(app.Pending) && ...
                app.ManualTarget == "" && isempty(app.Drag) && (~vertical || app.Target == ""));
            app.Controls.ManualGroove.Enable = tem_gate_measure_matlab.onOff(vertical);
            app.Controls.ReselectReference.Enable = tem_gate_measure_matlab.onOff(vertical);
            app.Controls.ReselectGroove.Enable = tem_gate_measure_matlab.onOff(vertical);
            if vertical
                app.Controls.Manual.Text = '手動橢圓底緣';
                instructions = ["1. 框選完整第三個橢圓並留白", "2. 框選黑色凹槽底端 B", ...
                    "   上緣含黑槽，下緣保留灰色背景", "   避開下方 U 形黑線", ...
                    "3. 放大檢查 A／B 線，可在各框內拖曳", "4. 按確認，再量下一組", ...
                    "A：橢圓黑色外圈最下緣", "B：黑色凹槽由暗轉亮的底端"];
            else
                app.Controls.Manual.Text = '手動指定兩邊';
                instructions = ["1. 框選完整橢圓，四周留白", "2. 檢查輪廓與左右邊界", ...
                    "3. 拖曳邊界，或手動指定兩邊", "4. 按確認，再量下一個", ...
                    "尺寸為水平座標差，不是擬合長軸"];
            end
            app.Controls.Help.Value = [instructions, "", "綠色：自動辨識輪廓", ...
                "黃色：待確認；紅色：已確認", "Enter 確認；Esc 取消整筆", ...
                "滾輪縮放；右鍵／中鍵拖曳平移", "座標以原圖左上角 (0,0) 為原點"].';
            rows = cell(numel(app.Measurements), 5);
            for k = 1:numel(app.Measurements)
                m = app.Measurements(k); d = tem_gate_measure_matlab.distance(m); nm = '—';
                if ~isempty(app.Scale), nm = sprintf('%.2f', d*app.Scale); end
                source = tem_gate_measure_matlab.sourceOf(m);
                if source == "auto", name = '自動'; elseif source == "manual", name = '手動'; else, name = '人工修正'; end
                if m.kind == "vertical_distance", kind = '垂直距離'; else, kind = '水平寬度'; end
                rows(k, :) = {m.number, sprintf('%.2f', d), nm, name, kind};
            end
            app.Table.Data = rows;
            delete(findall(app.Axes, 'Tag', 'TEMOverlay'));
            if isempty(app.Image), return; end
            for k = 1:numel(app.Measurements)
                tem_gate_measure_matlab.drawMeasurement(app.Axes, app.Measurements(k), app.Scale, [1 .4 .28], false);
            end
            if ~isempty(app.Pending)
                m = app.Pending;
                if m.kind == "horizontal_width"
                    app.drawRegion(m.roi, m.contour, '');
                    if ~isempty(app.ManualPoints)
                        tem_gate_measure_matlab.overlayLine(app.Axes, [app.ManualPoints(1) app.ManualPoints(1)], ...
                            [m.roi(2) m.roi(4)-1], [0 1 1]);
                    end
                else
                    app.drawRegion(m.reference_roi, m.reference_contour, 'A');
                    app.drawRegion(m.groove_roi, m.groove_contour, 'B');
                end
                tem_gate_measure_matlab.drawMeasurement(app.Axes, m, app.Scale, [1 1 0], true);
            end
            if ~isempty(app.Drag) && app.Drag.kind == "roi"
                corners = [min(app.Drag.start, app.Drag.last), max(app.Drag.start, app.Drag.last)];
                app.drawRegion(corners, [], '');
            end
        end

        function drawRegion(app, roi, contour, name)
            if isempty(roi), return; end
            rectangle(app.Axes, 'Position', [roi(1:2) roi(3:4)-roi(1:2)], ...
                'EdgeColor', 'yellow', 'LineStyle', '--', 'Tag', 'TEMOverlay', 'HitTest', 'off', 'PickableParts', 'none');
            if ~isempty(name)
                text(app.Axes, roi(1), roi(2), name, 'Color', 'yellow', 'VerticalAlignment', 'top', ...
                    'Tag', 'TEMOverlay', 'HitTest', 'off', 'PickableParts', 'none', 'Clipping', 'on');
            end
            if ~isempty(contour)
                contour = [contour; contour(1, :)];
                tem_gate_measure_matlab.overlayLine(app.Axes, contour(:, 1), contour(:, 2), [.33 1 .47]);
            end
        end

        function advanceVertical(app)
            app.Target = ""; app.ManualTarget = "";
            if ~isfinite(app.Pending.reference_y), app.ManualTarget = "reference";
            elseif isempty(app.Pending.groove_roi), app.Target = "groove";
            elseif ~isfinite(app.Pending.groove_y), app.ManualTarget = "groove";
            end
        end

        function resetPending(app)
            app.Pending = []; app.Drag = []; app.ManualPoints = [];
            app.ManualTarget = ""; app.Target = "reference";
        end

        function setStatus(app, message)
            app.Status = string(message); app.Controls.Status.Text = char(message);
        end

        function message = selectionPrompt(app)
            if app.Mode == "vertical", message = "步驟 1：框選完整的第三個橢圓，四周留白。";
            else, message = "框選單一完整橢圓，四周留些背景。";
            end
        end

        function previewStatus(app)
            if app.ManualTarget == "horizontal"
                if isempty(app.ManualPoints), app.setStatus("請在框內依序點選左右邊界，或取消重框。");
                else, app.setStatus("請點選另一側邊界。"); end
            elseif app.ManualTarget ~= ""
                if app.ManualTarget == "reference", name = "A：橢圓黑圈最下緣"; else, name = "B：黑槽由暗轉亮的底端"; end
                app.setStatus("請在對應框內點選 "+name+"，或按重框重新辨識。");
            elseif app.Mode == "vertical" && app.Target == "groove"
                app.setStatus("步驟 2：框選黑色凹槽底端 B，上緣含黑槽、下緣留灰色背景，避開 U 形黑線。");
            elseif app.Mode == "vertical" && app.Target == "reference"
                app.setStatus(app.selectionPrompt());
            elseif tem_gate_measure_matlab.isComplete(app.Pending)
                app.setStatus("待確認："+tem_gate_measure_matlab.measurementLabel(app.Pending, app.Scale)+"。可拖曳基準線修正。");
            end
        end

        function point = pointerImage(app)
            p = app.Axes.CurrentPoint; point = p(1, 1:2);
        end

        function yes = clickedAxes(app)
            object = app.Figure.CurrentObject; yes = false;
            while ~isempty(object) && isgraphics(object)
                if isequal(object, app.Axes), yes = true; return; end
                object = object.Parent;
            end
        end

        function ppu = pixelsPerUnit(app)
            box = getpixelposition(app.Axes, true);
            ppu = max(eps, min(box(3)/diff(app.Axes.XLim), box(4)/diff(app.Axes.YLim)));
        end

        function pointerDown(app)
            if isempty(app.Image) || ~isempty(app.Drag) || ~app.clickedAxes(), return; end
            point = app.pointerImage();
            if any(strcmp(app.Figure.SelectionType, {'alt','extend'}))
                app.Drag = struct('kind', "pan", 'start', app.Figure.CurrentPoint, ...
                    'xlim', app.Axes.XLim, 'ylim', app.Axes.YLim, 'ppu', app.pixelsPerUnit());
                app.refresh(); return;
            end
            if app.ManualTarget ~= "", app.pickPoint(point); return; end
            if app.Mode == "vertical" && app.Target ~= "" || isempty(app.Pending)
                if all(point >= 0) && point(1) < size(app.Image, 2) && point(2) < size(app.Image, 1)
                    app.Drag = struct('kind', "roi", 'start', point, 'last', point); app.refresh();
                end
                return;
            end
            m = app.Pending; tolerance = 8/app.pixelsPerUnit();
            if app.Mode == "horizontal" && point(2) >= m.roi(2)-tolerance && point(2) <= m.roi(4)+tolerance
                [distance, at] = min(abs(point(1)-[m.left m.right])); names = ["left" "right"];
                if distance <= tolerance, app.Drag = struct('kind', "edge", 'target', names(at)); end
            elseif app.Mode == "vertical"
                best = inf; chosen = "";
                for target = ["reference" "groove"]
                    roi = m.(target+"_roi"); y = m.(target+"_y");
                    if ~isempty(roi) && isfinite(y) && point(1) >= roi(1) && point(1) <= roi(3)-1
                        distance = abs(point(2)-y);
                        if distance <= tolerance && distance < best, best = distance; chosen = target; end
                    end
                end
                if chosen ~= "", app.Drag = struct('kind', "height", 'target', chosen); end
            end
            if isempty(app.Drag), app.setStatus("請確認／取消後再量下一筆；也可在框內拖曳基準線。"); end
            app.refresh();
        end

        function pointerMove(app)
            if isempty(app.Drag), return; end
            point = app.pointerImage();
            switch app.Drag.kind
                case "roi"
                    app.Drag.last = max([0 0], min([size(app.Image, 2) size(app.Image, 1)], point)); app.refresh();
                case "edge", app.adjustEdge(app.Drag.target, point(1));
                case "height", app.adjustHeight(app.Drag.target, point(2));
                case "pan"
                    delta = (app.Figure.CurrentPoint-app.Drag.start)/app.Drag.ppu;
                    app.Axes.XLim = app.Drag.xlim-delta(1); app.Axes.YLim = app.Drag.ylim+delta(2);
            end
        end

        function pointerUp(app)
            if isempty(app.Drag), return; end
            app.pointerMove(); drag = app.Drag; app.Drag = [];
            if drag.kind == "roi"
                roi = [floor(min(drag.start, drag.last)) ceil(max(drag.start, drag.last))];
                app.selectROI(roi);
            end
            app.refresh();
        end

        function scrolled(app, event)
            if isempty(app.Image), return; end
            point = app.pointerImage();
            if point(1) < app.Axes.XLim(1) || point(1) > app.Axes.XLim(2) || ...
                    point(2) < app.Axes.YLim(1) || point(2) > app.Axes.YLim(2), return; end
            app.zoomAt(point, 1.2^(-event.VerticalScrollCount));
        end

        function keyPressed(app, event)
            if strcmp(event.Key, 'escape'), app.cancelPending();
            elseif any(strcmp(event.Key, {'return','enter'})), app.confirmMeasurement();
            end
        end

        function tableSelected(app, event)
            if isempty(event.Indices), app.SelectedRows = [];
            else, app.SelectedRows = unique(event.Indices(:, 1)); end
        end

        function deleteSelected(app)
            rows = app.SelectedRows(app.SelectedRows <= numel(app.Measurements));
            if ~isempty(rows), app.deleteMeasurements([app.Measurements(rows).number]); end
        end

        function scaleEdited(app)
            try
                app.setScale(app.Controls.Scale.Value);
            catch exception
                app.Scale = []; if ~isempty(app.Measurements), app.Dirty = true; end
                app.refresh(); app.setStatus(exception.message);
            end
        end

        function allowed = canDiscard(app)
            allowed = true;
            if app.Dirty || ~isempty(app.Pending)
                choice = uiconfirm(app.Figure, '放棄未匯出的變更及待確認量測？', '尚有未儲存內容', ...
                    'Options', {'放棄','取消'}, 'DefaultOption', 2, 'CancelOption', 2);
                allowed = strcmp(choice, '放棄');
            end
        end

        function openDialog(app)
            [file, folder] = uigetfile({'*.jpg;*.jpeg;*.png;*.tif;*.tiff','影像'; '*.*','所有檔案'});
            if isequal(file, 0), return; end
            try
                app.loadImage(fullfile(folder, file));
            catch exception
                uialert(app.Figure, exception.message, '無法讀取圖片');
            end
        end

        function exportDialog(app)
            if isempty(app.Measurements), app.setStatus("請先確認至少一筆量測。"); return; end
            folder = uigetdir(fileparts(app.ImagePath), '選擇匯出資料夾');
            if isequal(folder, 0), return; end
            try
                app.exportConfirmed(folder);
            catch exception
                uialert(app.Figure, exception.message, '匯出失敗');
            end
        end

        function requestClose(app)
            if app.canDiscard(), delete(app); end
        end
    end

    methods (Static, Access = private)
        function state = onOff(value)
            if value, state = 'on'; else, state = 'off'; end
        end

        function source = manualSource(contour)
            if isempty(contour), source = "manual"; else, source = "manual_corrected"; end
        end

        function yes = insideROI(point, roi)
            yes = isnumeric(point) && numel(point) == 2 && all(isfinite(point)) && ...
                all(point >= roi(1:2)) && all(point <= roi(3:4)-1);
        end

        function object = showImage(ax, pixels)
            cla(ax);
            object = image(ax, 'CData', pixels, 'XData', [0 size(pixels, 2)-1], ...
                'YData', [0 size(pixels, 1)-1]);
            ax.YDir = 'reverse'; ax.DataAspectRatio = [1 1 1]; ax.Visible = 'off';
            ax.XLim = [-0.5 size(pixels, 2)-0.5]; ax.YLim = [-0.5 size(pixels, 1)-0.5];
            ax.NextPlot = 'add';
        end

        function object = overlayLine(ax, xs, ys, color)
            object = line(ax, xs, ys, 'Color', color, 'LineWidth', 1, ...
                'Tag', 'TEMOverlay', 'HitTest', 'off', 'PickableParts', 'none');
        end

        function drawArrow(ax, first, last, color)
            tem_gate_measure_matlab.overlayLine(ax, [first(1) last(1)], [first(2) last(2)], color);
            length = norm(last-first);
            if length == 0, return; end
            along = (last-first)/length; across = [-along(2) along(1)]; head = min(4, length/3);
            for k = 1:2
                if k == 1, tip = first; direction = along; else, tip = last; direction = -along; end
                wing1 = tip+head*direction+head/2*across; wing2 = tip+head*direction-head/2*across;
                tem_gate_measure_matlab.overlayLine(ax, [wing1(1) tip(1) wing2(1)], [wing1(2) tip(2) wing2(2)], color);
            end
        end

        function label = measurementLabel(m, scale)
            if m.kind == "vertical_distance", direction = 'V'; else, direction = 'H'; end
            label = string(sprintf('%s %.2f px', direction, tem_gate_measure_matlab.distance(m)));
            if m.number > 0, label = "#"+m.number+" "+label; end
            if ~isempty(scale), label = label+string(sprintf(' / %.2f nm', tem_gate_measure_matlab.distance(m)*scale)); end
        end

        function drawMeasurement(ax, m, scale, color, pending)
            complete = tem_gate_measure_matlab.isComplete(m);
            if m.kind == "vertical_distance"
                arrowX = NaN;
                if complete, arrowX = (m.reference_roi(1)+m.reference_roi(3)-1+m.groove_roi(1)+m.groove_roi(3)-1)/4; end
                for target = ["reference" "groove"]
                    roi = m.(target+"_roi"); y = m.(target+"_y");
                    if isempty(roi) || ~isfinite(y), continue; end
                    limits = [roi(1) roi(3)-1];
                    if complete, limits = [min(limits(1), arrowX) max(limits(2), arrowX)]; end
                    tem_gate_measure_matlab.overlayLine(ax, limits, [y y], color);
                end
                if ~complete, return; end
                tem_gate_measure_matlab.drawArrow(ax, [arrowX m.reference_y], [arrowX m.groove_y], color);
                anchor = min(m.reference_roi(1:2), m.groove_roi(1:2));
            else
                if ~complete, return; end
                for x = [m.left m.right]
                    tem_gate_measure_matlab.overlayLine(ax, [x x], [m.roi(2) m.roi(4)-1], color);
                end
                y = (m.roi(2)+m.roi(4)-1)/2;
                tem_gate_measure_matlab.drawArrow(ax, [m.left y], [m.right y], color);
                anchor = [m.left m.roi(2)];
            end
            label = tem_gate_measure_matlab.measurementLabel(m, scale);
            if pending, label = label+"（待確認）"; end
            object = text(ax, anchor(1), anchor(2), label, 'Color', color, 'BackgroundColor', 'black', ...
                'FontSize', 10, 'Interpreter', 'none', 'VerticalAlignment', 'bottom', ...
                'Margin', 2, 'Clipping', 'on', 'Tag', 'TEMOverlay', 'HitTest', 'off', 'PickableParts', 'none');
            % Keep the label in the image/viewport without changing measurement geometry.
            extent = object.Extent;
            object.Position(1) = max(ax.XLim(1), min(anchor(1), ax.XLim(2)-extent(3)));
            object.Position(2) = max(ax.YLim(1)+extent(4), min(anchor(2), ax.YLim(2)));
        end

        function gray = grayROI(image, roi)
            pixels = image(roi(2)+1:roi(4), roi(1)+1:roi(3), :);
            if size(pixels, 3) == 3
                % Match the RGB luminance convention of the Python/OpenCV version.
                gray = uint8(0.299*double(pixels(:, :, 1))+0.587*double(pixels(:, :, 2))+0.114*double(pixels(:, :, 3)));
            else
                gray = im2uint8(pixels);
            end
        end

        function values = percentile(data, percentages)
            % NumPy's linear percentile convention; no Statistics Toolbox needed.
            data = sort(data(:)); index = 1+(numel(data)-1)*percentages/100;
            lower = floor(index); upper = ceil(index); weight = index-lower;
            values = reshape(data(lower), size(index)).*(1-weight) + reshape(data(upper), size(index)).*weight;
        end

        function output = blurReflect(input, kernel)
            output = tem_gate_measure_matlab.blurColumn(input, kernel);
            output = tem_gate_measure_matlab.blurColumn(output.', kernel).';
        end

        function output = blurColumn(input, kernel)
            radius = (numel(kernel)-1)/2;
            % Reflect without repeating the edge pixel (OpenCV BORDER_REFLECT_101).
            rows = [radius+1:-1:2, 1:size(input, 1), size(input, 1)-1:-1:size(input, 1)-radius];
            output = conv2(input(rows, :), kernel(:), 'valid');
        end

        function [csvPath, pngPath] = reserveOutput(folder, stem)
            index = 0;
            while true
                suffix = "";
                if index > 0, suffix = "_"+index; end
                csvPath = fullfile(folder, string(stem)+"_measurements"+suffix+".csv");
                pngPath = fullfile(folder, string(stem)+"_annotated"+suffix+".png");
                csvFile = java.io.File(char(csvPath)); pngFile = java.io.File(char(pngPath));
                if ~csvFile.createNewFile(), index = index+1; continue; end
                try
                    created = pngFile.createNewFile();
                catch exception
                    delete(csvPath); rethrow(exception);
                end
                if created, return; end
                delete(csvPath); index = index+1;
            end
        end

        function writeCSV(path, cells)
            fid = fopen(path, 'w', 'n', 'UTF-8');
            if fid < 0, error('TEM:ExportWrite', '無法寫入 CSV。'); end
            cleanup = onCleanup(@() fclose(fid));
            fwrite(fid, uint8([239 187 191]), 'uint8');
            for r = 1:size(cells, 1)
                fields = cell(1, size(cells, 2));
                for c = 1:size(cells, 2)
                    value = cells{r, c};
                    if isnumeric(value), value = sprintf('%.17g', value); else, value = char(value); end
                    fields{c} = ['"' strrep(value, '"', '""') '"'];
                end
                if fprintf(fid, '%s\r\n', strjoin(fields, ',')) < 0
                    error('TEM:ExportWrite', 'CSV 寫入失敗。');
                end
            end
        end

        function exportPNG(image, measurements, scale, path)
            [h, w, ~] = size(image);
            fig = figure('Visible', 'off', 'Units', 'pixels', 'Position', [1 1 w h], ...
                'Color', 'black', 'MenuBar', 'none', 'ToolBar', 'none');
            cleanup = onCleanup(@() delete(fig));
            ax = axes(fig, 'Units', 'normalized', 'Position', [0 0 1 1]);
            tem_gate_measure_matlab.showImage(ax, image);
            ax.XLim = [-0.5 w-0.5]; ax.YLim = [-0.5 h-0.5];
            for k = 1:numel(measurements)
                tem_gate_measure_matlab.drawMeasurement(ax, measurements(k), scale, [1 70/255 40/255], false);
            end
            exportgraphics(ax, path, 'Units', 'pixels', 'Width', w, 'Height', h, ...
                'Padding', 0, 'BackgroundColor', 'black');
            info = imfinfo(path);
            if info.Width ~= w || info.Height ~= h
                error('TEM:ExportSize', 'PNG 輸出尺寸與原圖不同，已取消匯出。');
            end
        end
    end
end
