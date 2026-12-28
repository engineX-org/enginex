# Components

These are the components that engineX registers for every game, under the
names a scene file uses for them. The [scene format](scene-format.md) page
shows how a file writes them. A 2D game has every component that is not
marked "Only in 3D games".

Each table lists the fields a scene file can hold. The default is the value a
field gets when the file leaves it out, and "required" marks a field the file
must give. A file writes angles in degrees: a field whose name ends in `_deg`
holds an angle that the code keeps in radians or as a quaternion.
