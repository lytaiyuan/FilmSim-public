# Test fixtures

`DesktopShaders.metal` is a verbatim copy of the desktop app's
`Canvas/Shaders.metal` at commit `035ef4210ea4eb2b952295f9ac84e2c9256c25d7`.
The manual `MobileColourRegression` comparison reads it to compare the mobile
`mobileOutput` shader with the desktop `outputTransform` shader. It is not
part of the app target.
