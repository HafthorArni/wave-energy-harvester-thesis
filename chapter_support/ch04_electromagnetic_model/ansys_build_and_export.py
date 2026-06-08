import os
import json
import csv
from pathlib import Path

from ansys.aedt.core import Desktop
from ansys.aedt.core import Maxwell2d
from ansys.aedt.core.internal.aedt_versions import aedt_versions

SCRIPT_DIR = Path(__file__).resolve().parent
AEDT_STUDENT_EXE = r"C:\Program Files\ANSYS Inc\ANSYS Student\v252\AnsysEM\ansysedtsv.exe"
AEDT_ROOT = str(Path(AEDT_STUDENT_EXE).parent)

# Help PyAEDT discover this local Student installation on machines where
# the expected ANSYSEM_ROOT variables were not registered.
os.environ.setdefault("ANSYSEM_ROOT252", AEDT_ROOT)
aedt_versions.installed_versions["2025.2SV"] = AEDT_ROOT

# ========= USER CONFIG =========
AEDT_VERSION = "2025.2"
STUDENT_VERSION = True

PROJECT_NAME = "Magnetic_Rod_Verification"
DESIGN_NAME = "Rod_AboutZ_CorrectXZ"

# Keep project file rooted in the ANSYS folder.
PROJECT_PATH = str(SCRIPT_DIR / f"{PROJECT_NAME}.aedt")

NUM_MAGNETS_SIMULATED = 8

dim = {
    "magnet_radius": 13.0,   # mm
    "tube_wall": 0.5,        # mm
    "magnet_len": 23.0,      # mm
    "spacer_len": 7.0,       # mm
    "end_cap_1": 33.0,       # mm
    "end_cap_2": 54.0,       # mm
}

HC_MAG_STRICT = -1233800  # A/m

# Air padding in axisymmetric about-Z (RZ)
RADIAL_PAD_MM = 50.0     # +R
AXIAL_PAD_POS = 0.0      # +Z
AXIAL_PAD_NEG = 0.0      # -Z

# ========= EXPORT CONFIG (THIS IS THE IMPORTANT PART) =========
EXPORT_ENABLE = True

# Coil constraint you gave: ID = 28mm -> inner radius 14mm
EXPORT_R_MIN_MM = 27.0 / 2.0    # 13.5 mm
EXPORT_R_MAX_MM = 37.0

# Larger axial window than the original version.
EXPORT_Z_MIN_MM = -75.0
EXPORT_Z_MAX_MM = 75.0

# Lower resolution than before so export is faster.
EXPORT_DR_MM = 0.050
EXPORT_DZ_MM = 0.050

# Offset the sample grid by half a step so that NO sample point lands
# exactly on a material boundary.  The FEM mesh has element edges at
# every magnet/spacer/endcap interface, and those edges extend radially
# into the air gap.  Sampling right on an edge gives noisy values because
# the field calculator picks up the discontinuity between adjacent
# elements.  A half-step offset guarantees every point sits in the
# interior of an element where the field polynomial is clean.
EXPORT_Z_OFFSET_MM = EXPORT_DZ_MM / 2.0   # 0.025 mm
EXPORT_R_OFFSET_MM = EXPORT_DR_MM / 2.0   # 0.025 mm

EXPORT_TRY_QUANTITIES = [
    ("B", True),
    ("Mag_B", False),
    ("Bz", False),
    ("Br", False),
]

# Where exports go
EXPORT_DIR = SCRIPT_DIR / "exports_ansys"


def ensure_materials_axisym(m2d):
    if not m2d.materials.exists_material("N40_Up"):
        mat = m2d.materials.add_material("N40_Up")
        mat.permeability = 1.05
        mat.conductivity = 625000
        mat.set_magnetic_coercivity(HC_MAG_STRICT, 0, 0, 1)

    if not m2d.materials.exists_material("N40_Down"):
        mat = m2d.materials.add_material("N40_Down")
        mat.permeability = 1.05
        mat.conductivity = 625000
        mat.set_magnetic_coercivity(HC_MAG_STRICT, 0, 0, -1)

    if not m2d.materials.exists_material("SS_316L"):
        mat = m2d.materials.add_material("SS_316L")
        mat.permeability = 1.008
        mat.conductivity = 1350000


def clean_design(m2d):
    print("=== CLEAN START (results / setups / boundaries / mesh ops / geometry) ===")

    try:
        m2d.cleanup_solution(variations="All", entire_solution=True)
        print(" - Solution data cleaned.")
    except Exception as e:
        print(f" - cleanup_solution skipped: {e}")

    try:
        for s in list(getattr(m2d, "setup_names", [])):
            try:
                m2d.delete_setup(s)
                print(f" - Deleted setup: {s}")
            except Exception as e:
                print(f" - Could not delete setup '{s}': {e}")
    except Exception as e:
        print(f" - Setup cleanup skipped: {e}")

    try:
        for b in list(getattr(m2d, "boundaries", [])):
            bname = getattr(b, "name", "<unknown>")
            try:
                b.delete()
                print(f" - Deleted boundary: {bname}")
            except Exception as e:
                print(f" - Could not delete boundary '{bname}': {e}")
    except Exception as e:
        print(f" - Boundary cleanup skipped: {e}")

    try:
        m2d.mesh.delete_mesh_operations()
        print(" - Mesh operations deleted.")
    except Exception as e:
        print(f" - delete_mesh_operations skipped: {e}")

    try:
        objs = list(m2d.modeler.object_names)
        if objs:
            m2d.modeler.delete(objs)
            print(f" - Deleted {len(objs)} objects.")
        else:
            print(" - No geometry objects to delete.")
    except Exception as e:
        print(f" - Geometry cleanup skipped: {e}")


def build_axial_reference_table(total_len_mm: float):
    current_z = -(total_len_mm / 2.0)
    current_z += dim["end_cap_1"]

    magnets = []
    spacers = []

    for i in range(1, NUM_MAGNETS_SIMULATED + 1):
        z_start = current_z
        z_end = current_z + dim["magnet_len"]
        magnets.append(
            {
                "index": i,
                "z_start_mm": z_start,
                "z_end_mm": z_end,
                "z_center_mm": 0.5 * (z_start + z_end),
                "polarity": "Up" if (i % 2) != 0 else "Down",
            }
        )
        current_z = z_end

        if i < NUM_MAGNETS_SIMULATED:
            s_start = current_z
            s_end = current_z + dim["spacer_len"]
            spacers.append(
                {
                    "index": i,
                    "between_magnets": [i, i + 1],
                    "z_start_mm": s_start,
                    "z_end_mm": s_end,
                    "z_center_mm": 0.5 * (s_start + s_end),
                }
            )
            current_z = s_end

    return magnets, spacers


def choose_reference_spacer(spacers):
    if not spacers:
        return None
    return min(spacers, key=lambda s: abs(s["z_center_mm"]))


def write_pts_file_rz_grid(
    pts_path: Path,
    r_min_mm: float,
    r_max_mm: float,
    z_min_mm: float,
    z_max_mm: float,
    dr_mm: float,
    dz_mm: float,
    z_offset_mm: float = 0.0,
    r_offset_mm: float = 0.0,
    unit_line: str = "Unit=mm",
    y_mm: float = 0.0,
):
    pts_path.parent.mkdir(parents=True, exist_ok=True)

    if dr_mm <= 0 or dz_mm <= 0:
        raise ValueError("dr_mm and dz_mm must be > 0")

    nr = int(round((r_max_mm - r_min_mm) / dr_mm)) + 1
    nz = int(round((z_max_mm - z_min_mm) / dz_mm)) + 1

    print("\n=== WRITING .PTS GRID FILE ===")
    print(f"PTS: {pts_path}")
    print(f"R: {r_min_mm:.3f} -> {r_max_mm:.3f} mm  (Nr={nr}, dr={dr_mm}, r_offset={r_offset_mm})")
    print(f"Z: {z_min_mm:.3f} -> {z_max_mm:.3f} mm  (Nz={nz}, dz={dz_mm}, z_offset={z_offset_mm})")
    print("Grid order in file: z-major then r-minor (outer loop Z, inner loop R)")

    with open(pts_path, "w", newline="") as f:
        if unit_line:
            f.write(unit_line.strip() + "\n")

        for iz in range(nz):
            z = z_min_mm + iz * dz_mm + z_offset_mm
            for ir in range(nr):
                r = r_min_mm + ir * dr_mm + r_offset_mm
                f.write(f"{r:.6f}\t{y_mm:.6f}\t{z:.6f}\n")

    return nr, nz


def try_export_field_with_fields_calculator(
    m2d,
    solution_str: str,
    variations: dict | None,
    pts_file: Path,
    out_fld: Path,
    assignment: str = "Region",
    objects_type: str = "Surf",
):
    fc = m2d.post.fields_calculator

    for qty, is_vec in EXPORT_TRY_QUANTITIES:
        print(f"\n=== TRY EXPORT: qty='{qty}'  is_vector={is_vec} ===")
        try:
            fld_path = fc.export(
                quantity=qty,
                solution=solution_str,
                variations=variations,
                output_file=str(out_fld),
                sample_points=str(pts_file),
                export_with_sample_points=True,
                reference_coordinate_system="Global",
                export_in_si_system=False,
                export_field_in_reference=True,
                is_vector=is_vec,
                assignment=assignment,
                objects_type=objects_type,
            )

            if isinstance(fld_path, str) and Path(fld_path).exists() and Path(fld_path).stat().st_size > 0:
                print(f" - SUCCESS: {qty} exported to: {fld_path}")
                return Path(fld_path), qty, is_vec
            else:
                print(f" - FAIL (no file): return={fld_path}")

        except Exception as e:
            print(f" - FAIL: {qty} ({type(e).__name__}: {e})")

    raise RuntimeError(
        "FieldsCalculator.export failed for all tried quantities. "
        "If this happens, open AEDT -> Field Calculator and confirm the exact quantity names "
        "(often 'B' or 'Mag_B' are correct for magnetostatic)."
    )


def fld_to_csv(fld_path: Path, csv_path: Path):
    csv_path.parent.mkdir(parents=True, exist_ok=True)

    rows = []
    max_cols = 0

    with open(fld_path, "r", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if not s:
                continue
            if s.startswith(("#", "$", "Fields", "Grid", "Unit", "BEGIN", "END")):
                continue

            parts = s.replace(",", " ").split()
            try:
                nums = [float(p) for p in parts]
            except Exception:
                continue

            if len(nums) >= 4:
                rows.append(nums)
                if len(nums) > max_cols:
                    max_cols = len(nums)

    if not rows:
        raise RuntimeError(f"Could not find numeric data rows inside {fld_path}")

    for r in rows:
        if len(r) < max_cols:
            r.extend([float("nan")] * (max_cols - len(r)))

    if max_cols == 4:
        header = ["x", "y", "z", "val"]
    elif max_cols == 6:
        header = ["x", "y", "z", "v1", "v2", "v3"]
    elif max_cols == 7:
        header = ["x", "y", "z", "v1", "v2", "v3", "mag_or_extra"]
    else:
        header = ["c" + str(i) for i in range(1, max_cols + 1)]

    with open(csv_path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)

    print(f" - Wrote CSV: {csv_path}  (rows={len(rows)}, cols={max_cols})")


def export_bfield_rz(m2d, setup_name: str, total_len_mm: float):
    EXPORT_DIR.mkdir(parents=True, exist_ok=True)

    solution_str = f"{setup_name} : LastAdaptive"

    variations = None
    try:
        variations = m2d.available_variations.nominal_values
    except Exception:
        variations = None

    tag = f"R{EXPORT_R_MIN_MM:.1f}-{EXPORT_R_MAX_MM:.1f}_Z{EXPORT_Z_MIN_MM:.1f}-{EXPORT_Z_MAX_MM:.1f}_dr{EXPORT_DR_MM:.3f}_dz{EXPORT_DZ_MM:.3f}"
    pts_file = EXPORT_DIR / f"rz_points_{tag}.pts"
    fld_file = EXPORT_DIR / f"field_{tag}.fld"
    csv_file = EXPORT_DIR / f"field_{tag}.csv"
    meta_file = EXPORT_DIR / f"field_{tag}.json"

    nr, nz = write_pts_file_rz_grid(
        pts_path=pts_file,
        r_min_mm=EXPORT_R_MIN_MM,
        r_max_mm=EXPORT_R_MAX_MM,
        z_min_mm=EXPORT_Z_MIN_MM,
        z_max_mm=EXPORT_Z_MAX_MM,
        dr_mm=EXPORT_DR_MM,
        dz_mm=EXPORT_DZ_MM,
        z_offset_mm=EXPORT_Z_OFFSET_MM,
        r_offset_mm=EXPORT_R_OFFSET_MM,
        unit_line="Unit=mm",
        y_mm=0.0,
    )

    fld_path, qty_used, is_vec = try_export_field_with_fields_calculator(
        m2d=m2d,
        solution_str=solution_str,
        variations=variations,
        pts_file=pts_file,
        out_fld=fld_file,
        assignment="Region",
        objects_type="Surf",
    )

    fld_to_csv(fld_path, csv_file)

    magnets, spacers = build_axial_reference_table(total_len_mm)
    reference_spacer = choose_reference_spacer(spacers)

    meta = {
        "solution": solution_str,
        "quantity": qty_used,
        "is_vector": bool(is_vec),
        "units_points": "mm",
        "grid": {
            "r_min_mm": EXPORT_R_MIN_MM,
            "r_max_mm": EXPORT_R_MAX_MM,
            "z_min_mm": EXPORT_Z_MIN_MM,
            "z_max_mm": EXPORT_Z_MAX_MM,
            "dr_mm": EXPORT_DR_MM,
            "dz_mm": EXPORT_DZ_MM,
            "z_offset_mm": EXPORT_Z_OFFSET_MM,
            "r_offset_mm": EXPORT_R_OFFSET_MM,
            "Nr": nr,
            "Nz": nz,
            "order": "z-major then r-minor (for iz in 0..Nz-1, for ir in 0..Nr-1)",
            "point_mapping": "x=R, y=0, z=Z",
        },
        "geometry": {
            "num_magnets_simulated": NUM_MAGNETS_SIMULATED,
            "magnet_len_mm": dim["magnet_len"],
            "spacer_len_mm": dim["spacer_len"],
            "period_mm": 2.0 * (dim["magnet_len"] + dim["spacer_len"]),
            "total_length_mm": total_len_mm,
            "magnet_centers_mm": [m["z_center_mm"] for m in magnets],
            "spacer_centers_mm": [s["z_center_mm"] for s in spacers],
            "reference_spacer": reference_spacer,
        },
        "notes": [
            "If quantity='B' and is_vector=True, CSV columns are typically x,y,z,Bx,By,Bz (cartesian).",
            "For axisymmetric RZ at y=0, Bx behaves like Br and Bz is axial.",
        ],
    }
    with open(meta_file, "w") as f:
        json.dump(meta, f, indent=2)

    print(f" - Wrote metadata: {meta_file}")
    print("\n=== EXPORT COMPLETE ===")
    print(f"PTS: {pts_file}")
    print(f"FLD: {fld_path}")
    print(f"CSV: {csv_file}")
    print(f"META: {meta_file}")


def main():
    print("=== Launch / Connect AEDT + Maxwell2D ===")
    print(f"Project path: {PROJECT_PATH}")

    if not Path(AEDT_STUDENT_EXE).exists():
        raise FileNotFoundError(f"AEDT student executable not found: {AEDT_STUDENT_EXE}")

    Desktop(
        version=AEDT_VERSION,
        student_version=STUDENT_VERSION,
        new_desktop=False,
        non_graphical=False,
    )

    m2d = Maxwell2d(
        project=PROJECT_PATH,
        design=DESIGN_NAME,
        solution_type="Magnetostatic",
        version=AEDT_VERSION,
        student_version=STUDENT_VERSION,
        new_desktop=False,
    )

    m2d.modeler.model_units = "mm"

    print("=== Setting Solution Type: Magnetostatic, About Z ===")
    m2d.odesign.SetSolutionType("Magnetostatic", "about Z")

    clean_design(m2d)

    num_spacers = NUM_MAGNETS_SIMULATED - 1
    total_len = (
        dim["end_cap_1"]
        + NUM_MAGNETS_SIMULATED * dim["magnet_len"]
        + num_spacers * dim["spacer_len"]
        + dim["end_cap_2"]
    )

    print(f"\nTotal rod length simulated: {total_len:.3f} mm")

    ensure_materials_axisym(m2d)

    print("=== Building geometry ===")
    current_z = -(total_len / 2.0)

    m2d.modeler.create_rectangle(
        origin=[0, 0, current_z],
        sizes=[dim["end_cap_1"], dim["magnet_radius"]],
        name="EndCap_1",
        material="aluminum",
        plane="XZ",
    )
    current_z += dim["end_cap_1"]

    for i in range(1, NUM_MAGNETS_SIMULATED + 1):
        mat_name = "N40_Up" if (i % 2) != 0 else "N40_Down"

        m2d.modeler.create_rectangle(
            origin=[0, 0, current_z],
            sizes=[dim["magnet_len"], dim["magnet_radius"]],
            name=f"Magnet_{i}",
            material=mat_name,
            plane="XZ",
        )
        current_z += dim["magnet_len"]

        if i < NUM_MAGNETS_SIMULATED:
            current_z += dim["spacer_len"]

    m2d.modeler.create_rectangle(
        origin=[0, 0, current_z],
        sizes=[dim["end_cap_2"], dim["magnet_radius"]],
        name="EndCap_2",
        material="aluminum",
        plane="XZ",
    )

    m2d.modeler.create_rectangle(
        origin=[dim["magnet_radius"], 0, -(total_len / 2.0)],
        sizes=[total_len, dim["tube_wall"]],
        name="Housing_Tube",
        material="SS_316L",
        plane="XZ",
    )

    print("=== Creating Region ===")
    m2d.modeler.create_region(
        pad_value=[f"{RADIAL_PAD_MM}mm", f"{AXIAL_PAD_POS}mm", f"{AXIAL_PAD_NEG}mm"],
        pad_type="Absolute Offset",
    )

    print("=== Assigning Vector Potential A=0 (Smart Selection) ===")
    region_obj = m2d.modeler["Region"]
    edge_ids = []

    for e in region_obj.edges:
        v_ids = e.vertices
        pts = [v.position for v in v_ids]
        mid_x = sum([p[0] for p in pts]) / len(pts)
        if mid_x > 1.0:
            edge_ids.append(e.id)

    print(f"Region edges total: {len(region_obj.edges)}")
    print(f"Edges selected for A=0 (Expect 3): {len(edge_ids)} -> {edge_ids}")

    if len(edge_ids) == 3:
        m2d.assign_vector_potential(edge_ids, vector_value=0, boundary="Outer_A0")
        print("Boundary 'Outer_A0' assigned successfully.")
    else:
        raise RuntimeError("Could not correctly identify the 3 outer edges for A=0. Check selection logic.")

    setup_name = "Magnetostatic_Setup"
    print("=== Creating setup ===")
    setup = m2d.create_setup(name=setup_name, setup_type="Magnetostatic")
    setup.props["PercentError"] = 1.0
    setup.props["MaxPasses"] = 10
    setup.update()

    print("=== Solving ===")
    success = m2d.analyze_setup(setup_name)
    if success:
        print("Solve command issued successfully.")
    else:
        print("Solve command returned False.")

    print("=== Saving project ===")
    m2d.save_project()
    print("Saved.")

    if EXPORT_ENABLE:
        export_bfield_rz(m2d, setup_name=setup_name, total_len_mm=total_len)

    m2d.release_desktop(close_projects=False, close_desktop=False)
    print("Desktop released (AEDT stays open).")


if __name__ == "__main__":
    main()