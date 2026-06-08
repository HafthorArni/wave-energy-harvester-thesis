# CAD Models

CAD models for the wave energy harvester prototype, provided in a neutral portable format (STEP) and the editable Autodesk Fusion source (F3D).

![Full assembly](figures/Wave_Energy_Harvester_v3.png)

*Full assembly: the segmented magnetic rod, the coil carriage at centre, and the upper and lower mounting platforms.*

## Files

- `Wave_Energy_Harvester.step` / `Wave_Energy_Harvester.f3d` — Full assembly: the magnetic rod, coil carriage and reels, spacers, the electronics mounting platform, and fasteners.
- `coil_reel.step` / `coil_reel.f3d` — Single coil reel, as built. This is the correct reel geometry and mounts directly onto the carriage in the full assembly.

![Single coil reel](figures/coil_reel_v1.png)

*The as-built single coil reel, without a core.*

The STEP files open in essentially any CAD tool and are the right choice for viewing, printing, or reproduction. The F3D files preserve the full Fusion design history and parameters and are intended for anyone who wants to edit the design in Fusion.

## Parts in the full assembly that were not built

Two parts shown in `Wave_Energy_Harvester.step` / `.f3d` are from earlier design concepts. They were not part of the built prototype and are not referenced in the thesis:

- **Coil cores.** The coil reels in the full assembly include custom magnetic `core` parts. That cored-reel concept was not built or tested. The as-built reel is `coil_reel.step` / `.f3d`, without cores; the carriage uses three of these reels in place of the cored ones shown.
- **`end_stand`.** The end stand in the assembly was not built and is not part of the prototype.

In the Fusion (`.f3d`) version both are separate components, so they can be suppressed or deleted directly to get a model that matches the built prototype.

## Not modelled in the CAD

Some parts of the physical prototype are deliberately absent from the CAD geometry:

- The attached masses (added weights on the carriage).
- The elastic restoring ropes.
- The electronics. The platform that carries them is modelled, but the boards, sensors, and wiring are not.
