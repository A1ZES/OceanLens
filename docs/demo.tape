# Records docs/demo.gif with VHS (https://github.com/charmbracelet/vhs):
#   zig build -Doptimize=ReleaseSmall
#   vhs docs/demo.tape
Output docs/demo.gif

Set FontSize 16
Set Width 1300
Set Height 720
Set Padding 20
Set TypingSpeed 45ms

Hide
Type "export PATH=$PWD/zig-out/bin:$PATH && clear"
Enter
Show

Type "oceanlens 38.48 -8.89 --pretty --days 3"
Sleep 400ms
Enter
Sleep 5s

Type "oceanlens 38.48 -8.89 | head -25"
Sleep 400ms
Enter
Sleep 5s

Type "oceanlens 40.42 -3.70; echo exit=$?"
Sleep 400ms
Enter
Sleep 4s
