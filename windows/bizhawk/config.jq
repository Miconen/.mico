# Applied to BizHawk's config.ini (D:\Games\Emulation\Emulators\BizHawk-2.9.1)
# by `mico windows` when BizHawk isn't running (it rewrites the file on exit).
# BizHawk makes config.ini on its first start: start it once on a new PC.
# - Firmware (BIOS) from D:\Games\Emulation\BIOS.
# - Run in background (Archipelago's connector needs it), NymaShock for PSX.
# - Window 5x the game's size (aspect ratio is kept by default), memory
#   card flushed to disk now and then, controller input even while the
#   Archipelago client has focus.
# - Ape Escape's analog setup: port 1 as Dual Analog (fewer deadzone
#   problems), 6% stick deadzone for a DualShock 4.
# - PS1 controller: DualShock 4 over DirectInput (J1). Sticks get a 1.6
#   multiplier: without it full tilt (and diagonals) only walk in Ape Escape.
(.PathEntries.Paths[] | select(.Type == "Firmware" and .System == "Global_NULL")).Path = "D:/Games/Emulation/BIOS"
| .RunInBackground = true
| .PreferredCores.PSX = "Nymashock"
| .TargetZoomFactors.PSX = 5
| .DispFixAspectRatio = true
| .AutosaveSaveRAM = true
| .AcceptBackgroundInputControllerOnly = true
| .CoreSyncSettings["BizHawk.Emulation.Cores.Sony.PSX.Nymashock"].PortDevices["0"] = "dualanalog"
| .AllTrollers["PSX Front Panel"] += {"P1 Up":"X1 DpadUp, Up","P1 D-Pad Up":"J1 POV1U","P1 Thumbstick Up":"X1 DpadUp, Up","P1 Down":"X1 DpadDown, Down","P1 D-Pad Down":"J1 POV1D","P1 Thumbstick Down":"X1 DpadDown, Down","P1 Left":"X1 DpadLeft, Left","P1 D-Pad Left":"J1 POV1L","P1 Thumbstick Left":"X1 DpadLeft, Left","P1 Right":"X1 DpadRight, Right","P1 D-Pad Right":"J1 POV1R","P1 Thumbstick Right":"X1 DpadRight, Right","P1 Select":"J1 B9","P1 Start":"J1 B10","P1 Square":"X1 X, A","P1 □":"J1 B1","P1 Triangle":"X1 Y, S","P1 △":"J1 B4","P1 Circle":"X1 B, X","P1 ○":"J1 B3","P1 Cross":"X1 A, Z","P1 X":"J1 B2","P1 L1":"J1 B5","P1 R1":"J1 B6","P1 L2":"J1 B7","P1 R2":"J1 B8","P1 L3":"X1 LeftThumb, T","P1 Left Stick, Button":"J1 B11","P1 R3":"X1 RightThumb, Y","P1 Right Stick, Button":"J1 B12","P1 MODE":"D","P1 Analog":"J1 B13"}
| .AllTrollersAnalog["PSX Front Panel"] += {"P1 LStick X":{"Value":"X1 LeftThumbX Axis","Mult":1.0,"Deadzone":0.1},"P1 LStick Y":{"Value":"X1 LeftThumbY Axis","Mult":1.0,"Deadzone":0.1},"P1 RStick X":{"Value":"X1 RightThumbX Axis","Mult":1.0,"Deadzone":0.1},"P1 RStick Y":{"Value":"X1 RightThumbY Axis","Mult":1.0,"Deadzone":0.1},"P1 Left Stick Up / Down":{"Value":"J1 Y","Mult":1.6,"Deadzone":0.06},"P1 Left Stick Left / Right":{"Value":"J1 X","Mult":1.6,"Deadzone":0.06},"P1 Right Stick Up / Down":{"Value":"J1 RotationZ","Mult":1.6,"Deadzone":0.06},"P1 Right Stick Left / Right":{"Value":"J1 Z","Mult":1.6,"Deadzone":0.06}}
