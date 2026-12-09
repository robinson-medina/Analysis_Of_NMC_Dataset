%% PlotLiStrippingMethods_Cell35.m
% Summary: Recreates the proposed Figure 6 comparison using the specified
%          Cell_60 and Cell_12 post-charge segments. The residual is a
%          screening measure, not a validated stripping classification.
% Author: GitHub Copilot
% Date: 2026-12-03
% Input: Cell_60.csv and Cell_12.csv from the Zenodo ageing data.
% Output: Vector PDF and PNG in the script's journal figure-output directory.

clear; close all; clc;

%% Configuration
scriptDir = fileparts(mfilename('fullpath'));
functionsDir = fullfile(scriptDir, '..', '..', 'Functions');
if ~exist(functionsDir, 'dir')
    functionsDir = fullfile(scriptDir, '..', 'Functions');
end
if ~exist(fullfile(functionsDir, 'extractDVdtSegmentsAll.m'), 'file')
    error('Shared Functions folder not found from %s.', scriptDir);
end
addpath(functionsDir);

dataRoot = '\\tsn.tno.nl\RA-Data\SV\sv-072952\BTS Data\NEXTBMS\ZenodoRoot';
dataDir = fullfile(dataRoot, '4_Ageing', 'Cyclic_ageing_data');
cells = {'Cell_60', 'Cell_12'};
starts = [datetime(2024, 3, 12, 18, 12, 52), ...
          datetime(2024, 8, 20, 13, 52, 24)];
targetCurrent = -11.6; % Post-charge C/5 discharge [A].
fitWindow = [30, 400]; % Seconds since the current step.
alphaGrid = 0.10:0.02:2.00;
smoothWindow = 5; % Samples on the interpolated 1 s grid.
params = struct('tolerance_A', 0.1, 'minSegmentLength', 900, ...
    'maxSegmentLength', 1500, 'smoothWin', smoothWindow);
traces = struct([]);

%% Read only the interval around each selected segment
% The time column contains an absolute first timestamp followed by dwell
% times in seconds. Blocked reads avoid loading a full ageing CSV into memory.
for k = 1:numel(cells)
    csvPath = fullfile(dataDir, cells{k}, [cells{k} '.csv']);
    if ~isfile(csvPath)
        error('Ageing CSV not found: %s', csvPath);
    end
    fprintf('Reading %s around %s...\n', cells{k}, datestr(starts(k)));
    reader = System.IO.StreamReader(csvPath);
    readerCleanup = onCleanup(@() reader.Close());
    header = char(reader.ReadLine());
    if ~startsWith(header, 'Time,Voltage [V],Current [A],')
        error('Unexpected CSV header in %s.', csvPath);
    end
    firstRow = strsplit(char(reader.ReadLine()), ',');
    if numel(firstRow) < 3
        error('Missing first data row in %s.', csvPath);
    end
    origin = datetime(firstRow{1}, 'InputFormat', 'dd-MMM-yyyy HH:mm:ss.SSS');
    targetS = seconds(starts(k) - origin);
    windowStart = targetS - 120;
    windowEnd = targetS + params.maxSegmentLength + 120;
    if windowStart < 0
        error('Requested segment predates available data for %s.', cells{k});
    end

    blockSize = 1024 * 1024;
    buffer = NET.createArray('System.Char', blockSize);
    remainder = '';
    elapsed = 0;
    timeParts = {};
    voltageParts = {};
    currentParts = {};
    while elapsed <= windowEnd
        count = double(reader.ReadBlock(buffer, 0, blockSize));
        if count == 0
            break
        end
        block = char(System.String(buffer));
        block = [remainder, block(1:count)];
        lastNewline = find(block == newline, 1, 'last');
        if isempty(lastNewline)
            error('CSV record exceeds the read block in %s.', csvPath);
        end
        remainder = block(lastNewline + 1:end);
        parsed = textscan(block(1:lastNewline), '%f%f%f%*[^\n]', ...
            'Delimiter', ',', 'CollectOutput', true, 'EmptyValue', NaN);
        rows = parsed{1};
        if size(rows, 1) ~= sum(block(1:lastNewline) == newline) || ...
                any(~isfinite(rows(:, 1))) || any(rows(:, 1) < 0)
            error('Invalid elapsed time in %s.', csvPath);
        end
        blockTime = elapsed + cumsum(rows(:, 1));
        elapsed = blockTime(end);
        keep = blockTime >= windowStart & blockTime <= windowEnd;
        if any(keep)
            timeParts{end + 1} = blockTime(keep); %#ok<SAGROW>
            voltageParts{end + 1} = rows(keep, 2); %#ok<SAGROW>
            currentParts{end + 1} = rows(keep, 3); %#ok<SAGROW>
        end
    end
    clear readerCleanup
    if elapsed < windowEnd || isempty(timeParts)
        error('The requested interval is incomplete in %s.', csvPath);
    end
    timeS = vertcat(timeParts{:});
    voltage = vertcat(voltageParts{:});
    current = vertcat(currentParts{:});
    time = origin + seconds(timeS);
    % A gap must not join two separate constant-current segments.
    gap = find(diff(timeS) > 60);
    time(gap + 1) = NaT;
    current(gap + 1) = NaN;
    segments = extractDVdtSegmentsAll(time, voltage, current, timeS, ...
        targetCurrent, params);
    if isempty(segments)
        error('No post-charge segment found near %s for %s.', datestr(starts(k)), cells{k});
    end
    offsets = cellfun(@(s) abs(seconds(s.startTime - starts(k))), segments);
    matches = find(offsets < 2);
    if numel(matches) ~= 1
        error('Expected one segment within 2 s of %s for %s; found %d.', ...
            datestr(starts(k)), cells{k}, numel(matches));
    end
    segment = segments{matches};
    t = segment.timeS_interp;
    y = segment.dVdt_Vpers;
    inWindow = t >= fitWindow(1) & t <= fitWindow(2) & isfinite(y);
    if nnz(inWindow) ~= diff(fitWindow) + 1
        error('Incomplete fit window for %s.', cells{k});
    end
    tw = t(inWindow);
    yw = y(inWindow);
    bestRss = Inf;
    for alpha = alphaGrid
        A = [ones(numel(tw), 1), tw .^ (-alpha)];
        coefficients = A \ yw;
        residual = yw - A * coefficients;
        rss = sum(residual .^ 2);
        if rss < bestRss
            bestRss = rss;
            bestAlpha = alpha;
            bestCoefficients = coefficients;
        end
    end
    traces(k).time = t;
    traces(k).voltage = segment.voltage_interp;
    traces(k).derivative = y * 1000;
    traces(k).fitTime = tw;
    traces(k).fit = (bestCoefficients(1) + ...
        bestCoefficients(2) * tw .^ (-bestAlpha)) * 1000;
    traces(k).rmse = sqrt(bestRss / numel(tw)) * 1000;
    traces(k).alpha = bestAlpha;
    traces(k).startTime = segment.startTime;
    fprintf('%s: start %s, alpha %.2f, RMSE %.4f mV/s, N=%d\n', ...
        cells{k}, datestr(segment.startTime, 'yyyy-mm-dd HH:MM:SS.FFF'), ...
        bestAlpha, traces(k).rmse, numel(tw));
end

%% Publication-size voltage and derivative panels
fontName = 'Times New Roman';
fontSize = 8;
colors = [255 0 0; 1 17 181] ./ 255;
fig = figure('Units', 'centimeters', 'Position', [2 2 8.95 7.13], ...
    'Color', 'w', 'PaperPositionMode', 'auto', 'Visible', 'off');
layout = tiledlayout(fig, 2, 1, 'TileSpacing', 'compact', 'Padding', 'compact');
axV = nexttile(layout);
hold(axV, 'on');
shownVoltage = [];
for k = 1:numel(cells)
    shownVoltage = [shownVoltage; traces(k).voltage(traces(k).time <= 600)]; %#ok<AGROW>
end
voltageLimits = [min(shownVoltage) - 0.01, max(shownVoltage) + 0.01];
patch(axV, fitWindow([1 2 2 1]), voltageLimits([1 1 2 2]), [0.94 0.94 0.94], ...
    'EdgeColor', 'none', 'HandleVisibility', 'off');
hV = gobjects(1, numel(cells));
for k = 1:numel(cells)
    hV(k) = plot(axV, traces(k).time, traces(k).voltage, ...
        'Color', colors(k, :), 'LineWidth', 1.0);
end
xlim(axV, [0 600]);
ylim(axV, voltageLimits);
set(axV, 'XTickLabel', []);
ylabel(axV, 'Voltage [V]');
legend(axV, hV, {sprintf('Cell 60, 0 %sC, RMSE %.3f mV/s', char(176), traces(1).rmse), ...
    sprintf('Cell 12, 25 %sC, RMSE %.3f mV/s', char(176), traces(2).rmse)}, ...
    'Location', 'northoutside', 'Box', 'off', 'FontName', fontName, 'FontSize', fontSize);
text(axV, 0.98, 0.94, '(a)', 'Units', 'normalized', ...
    'FontName', fontName, 'FontSize', fontSize, 'HorizontalAlignment', 'right', ...
    'VerticalAlignment', 'top');

axD = nexttile(layout);
hold(axD, 'on');
derivativeLimits = [-0.95 0.1];
patch(axD, fitWindow([1 2 2 1]), derivativeLimits([1 1 2 2]), [0.94 0.94 0.94], ...
    'EdgeColor', 'none', 'HandleVisibility', 'off');
for k = 1:numel(cells)
    plot(axD, traces(k).time, traces(k).derivative, ...
        'Color', colors(k, :), 'LineWidth', 1.0);
    plot(axD, traces(k).fitTime, traces(k).fit, '--', ...
        'Color', colors(k, :), 'LineWidth', 1.0);
end
xlim(axD, [0 600]);
ylim(axD, derivativeLimits);
xlabel(axD, 'Time since current step [s]');
ylabel(axD, 'dV/dt [mV/s]');
text(axD, 0.02, 0.94, '(b)', 'Units', 'normalized', ...
    'FontName', fontName, 'FontSize', fontSize, 'VerticalAlignment', 'top');
text(axD, 0.98, 0.06, 'Fit window: 30-400 s; dashed: fit', 'Units', 'normalized', ...
    'FontName', fontName, 'FontSize', fontSize, ...
    'HorizontalAlignment', 'right', 'VerticalAlignment', 'bottom');

for ax = [axV, axD]
    set(ax, 'FontName', fontName, 'FontSize', fontSize, ...
        'LabelFontSizeMultiplier', 1, 'TitleFontSizeMultiplier', 1, ...
        'LineWidth', 0.8);
    grid(ax, 'on');
    box(ax, 'on');
end

%% Export both formats without changing the manuscript figure
outputDir = getFigureOutputDir('PlotLiStrippingMethods_Cell35');
pngFile = fullfile(outputDir, 'LiStrippingMethods_Reviewer2.png');
pdfFile = fullfile(outputDir, 'LiStrippingMethods_Reviewer2.pdf');
exportgraphics(fig, pngFile, 'Resolution', 300);
exportgraphics(fig, pdfFile, 'ContentType', 'vector');
fprintf('Saved:\n%s\n%s\n', pngFile, pdfFile);
