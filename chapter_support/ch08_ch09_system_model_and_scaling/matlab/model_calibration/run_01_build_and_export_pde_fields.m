%% run_01_build_and_export_pde_fields.m
% =================================================================
%  PURPOSE:
%    Build and solve the magnetostatic 2-D axisymmetric PDE model
%    of the segmented magnetic rod, then export TWO field maps:
%
%      1. Coil-window export (re-zeroed at reference spacer)
%         Used by coil_od_analysis.m for the OD sweep.
%         Fine resolution over a representative ±75 mm subsection.
%
%      2. Full-rod export (absolute coordinates)
%         Used by validate_and_analyze.m for the field validation
%         against measurements and for the full-rod visualisations
%         (Br heatmap, Br/Bz line scan).
%         Coarser resolution over the entire 1010 mm rod plus margin.
%
%  CSV columns (z-major, r-minor):
%    x  = r [mm]
%    y  = 0
%    z  = z [mm]   (re-zeroed for coil-window, absolute for full-rod)
%    v1 = Br [T]
%    v2 = 0
%    v3 = Bz [T]
% =================================================================
clear; clc; close all;

%% ===================== USER PARAMETERS =====================
caseName     = "A";                 % "A" (no tube, Br=1.46) or "B" (thin wall, Br=1.25)
murMag       = 1.05;                % NdFeB relative permeability
firstMagSign = +1;                  % +1 or -1 for polarity convention
mu0          = 1.2566370614e-6;     % vacuum permeability [H/m]

% Rod geometry (independent of case)
Lrod = 1.010;            % total rod length [m]
OD   = 0.027;            % rod outer diameter [m]
Nm   = 31;               % number of magnets
Lm   = 0.023;            % magnet length [m]
Ls   = 0.007;            % spacer length [m]
Le1  = 0.033;            % end cap 1 length [m]
Le2  = 0.054;            % end cap 2 length [m]

% Case-specific magnet/tube setup
switch upper(caseName)
    case "A"
        Br    = 1.46;          % effective remanence tuned to surface measurements [T]
        Rcore = OD / 2;        % magnet OD = rod OD
        tTube = 0.0;           % no tube modelled explicitly
        Rrod  = Rcore;
    case "B"
        Br    = 1.25;          % thin-wall OEM-inferred remanence [T]
        Rcore = 0.0130;        % 26 mm magnetic core diameter
        tTube = 0.0005;        % 0.5 mm steel tube wall
        Rrod  = Rcore + tTube;
    otherwise
        error("caseName must be ""A"" or ""B"".");
end

Mmag = Br / mu0;          % magnetisation magnitude [A/m]

% Air domain and mesh controls
Rair  = 0.10;             % outer radius of air domain [m]
Lpad  = 0.20;             % axial padding either side of rod [m]
Hair  = 0.02;             % global max element size in air [m]
Hrod  = 0.001;            % target element size near rod edges [m]
Hgrad = 1.10;             % mesh growth rate

% Reference spacer (closest to rod centre)
refSpacerIndex = 16;
z_ref_m = Le1 + refSpacerIndex*Lm + (refSpacerIndex-1)*Ls + Ls/2;

% --- Coil-window export grid (re-zeroed at reference spacer) ---
COIL_Z_MIN_MM =  -75.0;
COIL_Z_MAX_MM =   75.0;
COIL_R_MIN_MM =   13.5;
COIL_R_MAX_MM =   37.0;
COIL_DZ_MM    =    0.10;
COIL_DR_MM    =    0.10;
COIL_Z_OFFSET_MM = COIL_DZ_MM / 2;
COIL_R_OFFSET_MM = COIL_DR_MM / 2;

% --- Full-rod export grid (absolute coordinates) ---
FULL_Z_MIN_MM =  -30.0;
FULL_Z_MAX_MM =  Lrod*1e3 + 30.0;     % 1040 mm
FULL_R_MIN_MM =    0.0;
FULL_R_MAX_MM =   38.0;
FULL_DZ_MM    =    1.0;
FULL_DR_MM    =    0.5;
FULL_Z_OFFSET_MM = FULL_DZ_MM / 2;
FULL_R_OFFSET_MM = FULL_DR_MM / 2;

% Output folder
scriptDir = fileparts(mfilename('fullpath'));
exportDir = fullfile(scriptDir, '..', '..', 'data', 'pde_fields');
if ~exist(exportDir, "dir"); mkdir(exportDir); end

%% ===================== BUILD GEOMETRY =====================
fprintf("Building geometry (case %s)...\n", upper(caseName));

names = {};
gdm   = zeros(10, 0);
x1s = []; x2s = []; z1s = []; z2s = [];

% Air regions
[gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
    "AOUT", Rrod, Rair, -Lpad, Lrod + Lpad);
[gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
    "ALFT", 0, Rrod, -Lpad, 0);
[gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
    "ARGT", 0, Rrod, Lrod, Lrod + Lpad);

% Tube (case B only)
if tTube > 0
    [gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
        "TUBE", Rcore, Rrod, 0, Lrod);
end

% End cap 1
[gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
    "END1", 0, Rcore, 0, Le1);

% Magnet/spacer stack
z = Le1;
for i = 1:Nm
    [gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
        sprintf("M%03d", i), 0, Rcore, z, z + Lm);
    z = z + Lm;

    if i < Nm
        [gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
            sprintf("S%03d", i), 0, Rcore, z, z + Ls);
        z = z + Ls;
    end
end

% End cap 2
[gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s, ...
    "END2", 0, Rcore, z, Lrod);

% Decompose
ns = char(names);
ns = ns';
sf = strjoin(names, "+");
g  = decsg(gdm, sf, ns);

%% ===================== FEM MODEL SETUP =====================
fprintf("Setting up FEM model...\n");

model = femodel(AnalysisType="magnetostatic", Geometry=g);
model.PlanarType = "axisymmetric";
model.VacuumPermeability = mu0;
geo = model.Geometry;

% Map each named rectangle to a FaceID
faceID = containers.Map('KeyType','char','ValueType','double');
for k = 1:numel(names)
    rp = 0.5 * (x1s(k) + x2s(k));
    zp = 0.5 * (z1s(k) + z2s(k));
    faceID(names{k}) = nearestFace(geo, [rp zp]);
end

% Default material: air everywhere
mpAir = materialProperties(RelativePermeability=1);
model.MaterialProperties = repmat(mpAir, 1, geo.NumFaces);

% Magnet material with alternating axial magnetisation
for i = 1:Nm
    nm  = sprintf("M%03d", i);
    fid = faceID(nm);
    model.MaterialProperties(fid) = materialProperties(RelativePermeability=murMag);
    sgn = firstMagSign * (-1)^(i-1);
    model.FaceLoad(fid) = faceLoad(Magnetization=[0; sgn*Mmag]);
end

% Boundary conditions: A_phi = 0 on outer boundaries and on axis
zS = linspace(-Lpad, Lrod + Lpad, 400).';
rS = linspace(0, Rair, 200).';

eOuterR = nearestEdge(geo, [Rair * ones(size(zS)) zS]);
eBottom = nearestEdge(geo, [rS -Lpad * ones(size(rS))]);
eTop    = nearestEdge(geo, [rS (Lrod + Lpad) * ones(size(rS))]);
eAxis   = nearestEdge(geo, [zeros(size(zS)) zS]);

bcEdges = unique([eOuterR(:); eBottom(:); eTop(:); eAxis(:)]);
model.EdgeBC(bcEdges) = edgeBC(MagneticPotential=0);

%% ===================== MESH AND SOLVE =====================
fprintf("Generating mesh...\n");

fidAOUT  = faceID('AOUT');
refFaces = setdiff(1:geo.NumFaces, fidAOUT);
refEdges = unique(faceEdges(geo, refFaces));

model = generateMesh(model, ...
    Hmax=Hair, ...
    Hmin=Hrod/3, ...
    Hgrad=Hgrad, ...
    Hedge={refEdges, Hrod}, ...
    GeometricOrder="quadratic");

fprintf("Solving FEM model...\n");
tSolve = tic;
R = solve(model);
fprintf("Solve complete in %.1f s.\n", toc(tSolve));

%% ===================== COIL-WINDOW EXPORT =====================
fprintf("\n[Coil-window export] Building field map...\n");
fprintf("[Coil-window export] Reference spacer #%d at z = %.4f m\n", ...
    refSpacerIndex, z_ref_m);

% Re-zeroed export grid
z_coil_mm = (COIL_Z_MIN_MM + COIL_Z_OFFSET_MM) : COIL_DZ_MM : ...
            (COIL_Z_MAX_MM - COIL_Z_OFFSET_MM/2);
r_coil_mm = (COIL_R_MIN_MM + COIL_R_OFFSET_MM) : COIL_DR_MM : ...
            (COIL_R_MAX_MM - COIL_R_OFFSET_MM/2);
Nz_coil = numel(z_coil_mm);
Nr_coil = numel(r_coil_mm);

fprintf("[Coil-window export] Grid: Nz = %d, Nr = %d, total = %d points\n", ...
    Nz_coil, Nr_coil, Nz_coil*Nr_coil);

% Translate back to absolute model coordinates for evaluation
z_coil_eval_m = z_coil_mm * 1e-3 + z_ref_m;
r_coil_eval_m = r_coil_mm * 1e-3;

[Z_COIL, R_COIL] = meshgrid(z_coil_eval_m, r_coil_eval_m);

fprintf("[Coil-window export] Interpolating... ");
tInterp = tic;
intrp_coil = R.interpolateMagneticFlux(R_COIL(:), Z_COIL(:));
fprintf("done in %.1f s.\n", toc(tInterp));

Br_coil = reshape(intrp_coil.Bx, [Nr_coil, Nz_coil]);
Bz_coil = reshape(intrp_coil.By, [Nr_coil, Nz_coil]);

% Build CSV (z-major, r-minor)
[Z_full_mm_coil, R_full_mm_coil] = meshgrid(z_coil_mm, r_coil_mm);
T_coil = table( ...
    R_full_mm_coil(:), zeros(Nr_coil*Nz_coil, 1), Z_full_mm_coil(:), ...
    Br_coil(:), zeros(Nr_coil*Nz_coil, 1), Bz_coil(:), ...
    'VariableNames', {'x','y','z','v1','v2','v3'});

baseName_coil = sprintf("field_PDE_case_%s_coil_window", upper(caseName));
csvPath_coil  = fullfile(exportDir, baseName_coil + ".csv");
jsonPath_coil = fullfile(exportDir, baseName_coil + ".json");
writetable(T_coil, csvPath_coil);
fprintf("[Coil-window export] CSV written: %s\n", csvPath_coil);

meta_coil = build_meta_struct(caseName, Br, murMag, firstMagSign, ...
    Lrod, OD, Rrod, Rcore, tTube, Nm, Lm, Ls, Le1, Le2, ...
    refSpacerIndex, 0.0, z_ref_m*1e3, ...                  % re-zeroed: spacer at z=0
    Nr_coil, Nz_coil, ...
    COIL_R_MIN_MM, COIL_R_MAX_MM, COIL_Z_MIN_MM, COIL_Z_MAX_MM, ...
    COIL_DR_MM, COIL_DZ_MM, COIL_R_OFFSET_MM, COIL_Z_OFFSET_MM, ...
    "coil_window", "z re-zeroed at reference spacer");
write_json(meta_coil, jsonPath_coil);
fprintf("[Coil-window export] JSON written: %s\n", jsonPath_coil);

%% ===================== FULL-ROD EXPORT =====================
fprintf("\n[Full-rod export] Building field map...\n");

% Absolute z coordinates
z_full_mm = (FULL_Z_MIN_MM + FULL_Z_OFFSET_MM) : FULL_DZ_MM : ...
            (FULL_Z_MAX_MM - FULL_Z_OFFSET_MM/2);
r_full_mm = (FULL_R_MIN_MM + FULL_R_OFFSET_MM) : FULL_DR_MM : ...
            (FULL_R_MAX_MM - FULL_R_OFFSET_MM/2);
Nz_full = numel(z_full_mm);
Nr_full = numel(r_full_mm);

fprintf("[Full-rod export] Grid: Nz = %d, Nr = %d, total = %d points\n", ...
    Nz_full, Nr_full, Nz_full*Nr_full);

% Absolute coordinates: directly used for evaluation
z_full_eval_m = z_full_mm * 1e-3;
r_full_eval_m = r_full_mm * 1e-3;

[Z_FULL, R_FULL] = meshgrid(z_full_eval_m, r_full_eval_m);

fprintf("[Full-rod export] Interpolating... ");
tInterp = tic;
intrp_full = R.interpolateMagneticFlux(R_FULL(:), Z_FULL(:));
fprintf("done in %.1f s.\n", toc(tInterp));

Br_full = reshape(intrp_full.Bx, [Nr_full, Nz_full]);
Bz_full = reshape(intrp_full.By, [Nr_full, Nz_full]);

% Build CSV (z-major, r-minor)
[Z_full_mm_full, R_full_mm_full] = meshgrid(z_full_mm, r_full_mm);
T_full = table( ...
    R_full_mm_full(:), zeros(Nr_full*Nz_full, 1), Z_full_mm_full(:), ...
    Br_full(:), zeros(Nr_full*Nz_full, 1), Bz_full(:), ...
    'VariableNames', {'x','y','z','v1','v2','v3'});

baseName_full = sprintf("field_PDE_case_%s_full_rod", upper(caseName));
csvPath_full  = fullfile(exportDir, baseName_full + ".csv");
jsonPath_full = fullfile(exportDir, baseName_full + ".json");
writetable(T_full, csvPath_full);
fprintf("[Full-rod export] CSV written: %s\n", csvPath_full);

meta_full = build_meta_struct(caseName, Br, murMag, firstMagSign, ...
    Lrod, OD, Rrod, Rcore, tTube, Nm, Lm, Ls, Le1, Le2, ...
    refSpacerIndex, z_ref_m*1e3, z_ref_m*1e3, ...          % absolute: spacer at z_ref
    Nr_full, Nz_full, ...
    FULL_R_MIN_MM, FULL_R_MAX_MM, FULL_Z_MIN_MM, FULL_Z_MAX_MM, ...
    FULL_DR_MM, FULL_DZ_MM, FULL_R_OFFSET_MM, FULL_Z_OFFSET_MM, ...
    "full_rod", "z in absolute model coordinates (z=0 at rod start)");
write_json(meta_full, jsonPath_full);
fprintf("[Full-rod export] JSON written: %s\n", jsonPath_full);

fprintf("\nDone. Both exports saved in:\n  %s\n", exportDir);

%% =========================================================================
%  LOCAL FUNCTIONS
%  =========================================================================
function [gdm,names,x1s,x2s,z1s,z2s] = addRect(gdm,names,x1s,x2s,z1s,z2s,nm,x1,x2,z1,z2)
    % Append a rectangle to the decsg geometry description.
    gd = [3; 4; x1; x2; x2; x1; z1; z1; z2; z2];
    gdm(:, end+1) = gd;
    names{end+1} = char(nm);
    x1s(end+1) = x1;  x2s(end+1) = x2;
    z1s(end+1) = z1;  z2s(end+1) = z2;
end

function meta = build_meta_struct(caseName, Br, mur, firstMagSign, ...
        Lrod, OD, Rrod, Rcore, tTube, Nm, Lm, Ls, Le1, Le2, ...
        refSpacerIndex, refSpacerZ_mm, refSpacerZAbs_mm, ...
        Nr, Nz, r_min, r_max, z_min, z_max, dr, dz, r_offset, z_offset, ...
        export_kind, z_convention)
    % Build the JSON metadata struct in the format the downstream scripts
    % (validate_and_analyze.m, coil_od_analysis.m) expect.
    meta = struct();
    meta.source       = "MATLAB PDE Toolbox femodel magnetostatic axisymmetric";
    meta.script       = "matlab_export.m";
    meta.case_name    = char(caseName);
    meta.export_kind  = char(export_kind);
    meta.z_convention = char(z_convention);

    meta.material = struct( ...
        "Br_T", Br, "mur", mur, "first_magnet_sign", firstMagSign);

    meta.geometry = struct( ...
        "Lrod_mm",   Lrod  * 1e3, ...
        "OD_mm",     OD    * 1e3, ...
        "Rrod_mm",   Rrod  * 1e3, ...
        "Rcore_mm",  Rcore * 1e3, ...
        "tTube_mm",  tTube * 1e3, ...
        "n_magnets", Nm, ...
        "Lm_mm",     Lm * 1e3, ...
        "Ls_mm",     Ls * 1e3, ...
        "Le1_mm",    Le1 * 1e3, ...
        "Le2_mm",    Le2 * 1e3);

    meta.geometry.reference_spacer = struct( ...
        "index",                 refSpacerIndex, ...
        "z_center_mm",           refSpacerZ_mm, ...
        "z_center_absolute_mm",  refSpacerZAbs_mm);

    meta.grid = struct( ...
        "Nr", Nr, "Nz", Nz, ...
        "r_min_mm", r_min, "r_max_mm", r_max, ...
        "z_min_mm", z_min, "z_max_mm", z_max, ...
        "dr_mm", dr, "dz_mm", dz, ...
        "r_offset_mm", r_offset, "z_offset_mm", z_offset);

    meta.column_order_csv = "z-major, r-minor (sortrows by z then x)";
    meta.column_meanings = struct( ...
        "x",  "r coordinate [mm]", ...
        "y",  "always 0, axisymmetric slice", ...
        "z",  "z coordinate [mm], see z_convention field", ...
        "v1", "Br radial component [T]", ...
        "v2", "always 0, axisymmetric slice", ...
        "v3", "Bz axial component [T]");
end

function write_json(meta, jsonPath)
    jsonStr = jsonencode(meta, 'PrettyPrint', true);
    fid = fopen(jsonPath, 'w');
    if fid < 0; error("Could not open JSON file: %s", jsonPath); end
    fwrite(fid, jsonStr, 'char');
    fclose(fid);
end
