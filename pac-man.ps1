#Requires -Version 5.1

<#
    Unicode PowerShell Pac-Man
    ---------------------------------------
    Controls:
      Arrow keys or W/A/S/D = Move
      P = Pause
      Q or Escape = Quit

    Notes:
      - Unicode symbols are created from code points, so the script can be
        saved safely even when Windows PowerShell 5.1 handles UTF-8 poorly.
      - Every level generates a new random maze.
      - Power pellets and eaten ghosts display a two-second popup.
      - Fruits appear as temporary bonus items.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ------------------------------------------------------------
# Console setup
# ------------------------------------------------------------

try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    [Console]::InputEncoding  = [System.Text.UTF8Encoding]::new($false)
}
catch {
    # Some older hosts do not allow both properties to be changed.
}

[Console]::CursorVisible = $false
[Console]::Title = "Unicode PowerShell Pac-Man"

# ------------------------------------------------------------
# Unicode symbols created from code points
# ------------------------------------------------------------

$U = @{
    Horizontal    = [char]0x2500 # ─
    Vertical      = [char]0x2502 # │
    TopLeft       = [char]0x250C # ┌
    TopRight      = [char]0x2510 # ┐
    BottomLeft    = [char]0x2514 # └
    BottomRight   = [char]0x2518 # ┘
    TeeRight      = [char]0x251C # ├
    TeeLeft       = [char]0x2524 # ┤
    TeeDown       = [char]0x252C # ┬
    TeeUp         = [char]0x2534 # ┴
    Cross         = [char]0x253C # ┼
    Block         = [char]0x2588 # █

    # Emoji are created from Unicode code points because Windows
    # PowerShell 5.1 cannot store them in a single [char].
    PacClosed     = [char]::ConvertFromUtf32(0x1F7E1) # 🟡
    PacOpen       = [char]::ConvertFromUtf32(0x1F60B) # 😋
    PowerPellet   = [char]::ConvertFromUtf32(0x1F534) # 🔴
    Ghost         = [char]::ConvertFromUtf32(0x1F47B) # 👻
    Frightened    = [char]::ConvertFromUtf32(0x1F7E6) # 🟦
    FrightenedEnd = [char]::ConvertFromUtf32(0x2B1C)  # ⬜
    Fruit         = [char]::ConvertFromUtf32(0x1F352) # 🍒
    Pellet        = [char]0x00B7                       # ·
}
# ------------------------------------------------------------
# Game configuration
# ------------------------------------------------------------

$Config = @{
    MazeWidth          = 39
    MazeHeight         = 23
    StartingLives      = 3
    PowerDurationMs    = 8000
    FruitDurationMs    = 9000
    PopupDurationMs = 1000
    BaseFrameDelayMs   = 130
    MinimumDelayMs     = 65
    ExtraOpenings      = 28
}

if (($Config.MazeWidth % 2) -eq 0 -or ($Config.MazeHeight % 2) -eq 0) {
    throw "MazeWidth and MazeHeight must be odd numbers."
}

$Game = [ordered]@{
    Score             = 0
    Lives             = $Config.StartingLives
    Level             = 1
    PelletsRemaining  = 0
    InitialPellets    = 0
    PowerRemainingMs  = 0
    GhostCombo        = 0
    FruitRemainingMs  = 0
    Fruit             = $null
    FruitStage1       = $false
    FruitStage2       = $false
    CurrentDirection  = "Right"
    RequestedDirection= "Right"
    FrameNumber       = 0
    Paused            = $false
    GameOver          = $false
}

$script:Maze = $null
$script:MazeWidth = $Config.MazeWidth
$script:CellWidth = 2
$script:ScreenMazeWidth = $script:MazeWidth * $script:CellWidth
$script:MazeHeight = $Config.MazeHeight
$script:PacMan = $null
$script:PacManPrevious = $null
$script:Ghosts = @()
$script:ResetClock = $false

# ------------------------------------------------------------
# Basic helpers
# ------------------------------------------------------------

function New-Position {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y
    )

    [PSCustomObject]@{
        X = $X
        Y = $Y
    }
}

function Copy-Position {
    param([Parameter(Mandatory)]$Position)

    New-Position -X $Position.X -Y $Position.Y
}

function Test-SamePosition {
    param(
        [Parameter(Mandatory)]$First,
        [Parameter(Mandatory)]$Second
    )

    return ($First.X -eq $Second.X -and $First.Y -eq $Second.Y)
}

function Get-OppositeDirection {
    param([Parameter(Mandatory)][string]$Direction)

    switch ($Direction) {
        "Up"    { return "Down" }
        "Down"  { return "Up" }
        "Left"  { return "Right" }
        "Right" { return "Left" }
        default { return "" }
    }
}

function Get-DirectionSymbol {
    if (($Game.FrameNumber % 4) -lt 2) {
        return [string]$U.PacClosed
    }

    return [string]$U.PacOpen
}

function Get-NextPosition {
    param(
        [Parameter(Mandatory)]$Position,
        [Parameter(Mandatory)][string]$Direction
    )

    $x = $Position.X
    $y = $Position.Y

    switch ($Direction) {
        "Up"    { $y-- }
        "Down"  { $y++ }
        "Left"  { $x-- }
        "Right" { $x++ }
    }

    New-Position -X $x -Y $y
}

function Test-InMaze {
    param([Parameter(Mandatory)]$Position)

    return (
        $Position.X -ge 0 -and
        $Position.X -lt $script:MazeWidth -and
        $Position.Y -ge 0 -and
        $Position.Y -lt $script:MazeHeight
    )
}

function Test-Walkable {
    param([Parameter(Mandatory)]$Position)

    if (-not (Test-InMaze -Position $Position)) {
        return $false
    }

    return $script:Maze[$Position.Y][$Position.X] -ne "#"
}

function Get-ManhattanDistance {
    param(
        [Parameter(Mandatory)]$First,
        [Parameter(Mandatory)]$Second
    )

    return (
        [Math]::Abs($First.X - $Second.X) +
        [Math]::Abs($First.Y - $Second.Y)
    )
}

function Write-At {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y,
        [Parameter(Mandatory)][string]$Text,
        [ConsoleColor]$ForegroundColor = [ConsoleColor]::White,
        [ConsoleColor]$BackgroundColor = [ConsoleColor]::Black
    )

    if (
        $X -lt 0 -or $Y -lt 0 -or
        $X -ge [Console]::BufferWidth -or
        $Y -ge [Console]::BufferHeight
    ) {
        return
    }

    try {
        [Console]::SetCursorPosition($X, $Y)
        [Console]::ForegroundColor = $ForegroundColor
        [Console]::BackgroundColor = $BackgroundColor
        [Console]::Write($Text)
    }
    catch {
        # Ignore temporary drawing errors caused by resizing.
    }
}

function Write-Cell {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y,
        [Parameter(Mandatory)][string]$Text,
        [ConsoleColor]$ForegroundColor = [ConsoleColor]::White,
        [ConsoleColor]$BackgroundColor = [ConsoleColor]::Black
    )

    # Every logical maze cell occupies two terminal columns. Emoji normally
    # render as two columns in the VS Code integrated terminal.
    $screenX = $X * $script:CellWidth

    Write-At `
        -X $screenX `
        -Y $Y `
        -Text $Text `
        -ForegroundColor $ForegroundColor `
        -BackgroundColor $BackgroundColor
}


# ------------------------------------------------------------
# Random maze generation
# ------------------------------------------------------------

function New-BlankMaze {
    $maze = [System.Collections.Generic.List[object]]::new()

    for ($y = 0; $y -lt $script:MazeHeight; $y++) {
        $row = New-Object char[] $script:MazeWidth

        for ($x = 0; $x -lt $script:MazeWidth; $x++) {
            $row[$x] = "#"
        }

        $maze.Add($row)
    }

    return $maze.ToArray()
}

function Get-UnvisitedMazeNeighbors {
    param(
        [Parameter(Mandatory)]$Maze,
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y
    )

    $neighbors = [System.Collections.Generic.List[object]]::new()

    $candidates = @(
        @{ X = $X;     Y = $Y - 2 },
        @{ X = $X + 2; Y = $Y     },
        @{ X = $X;     Y = $Y + 2 },
        @{ X = $X - 2; Y = $Y     }
    )

    foreach ($candidate in $candidates) {
        if (
            $candidate.X -gt 0 -and
            $candidate.X -lt ($script:MazeWidth - 1) -and
            $candidate.Y -gt 0 -and
            $candidate.Y -lt ($script:MazeHeight - 1) -and
            $Maze[$candidate.Y][$candidate.X] -eq "#"
        ) {
            $neighbors.Add(
                (New-Position -X $candidate.X -Y $candidate.Y)
            )
        }
    }

    return $neighbors.ToArray()
}

function Add-RandomMazeOpenings {
    param([Parameter(Mandatory)]$Maze)

    $made = 0
    $attempts = 0
    $maximumAttempts = $Config.ExtraOpenings * 20

    while ($made -lt $Config.ExtraOpenings -and $attempts -lt $maximumAttempts) {
        $attempts++

        $x = Get-Random -Minimum 1 -Maximum ($script:MazeWidth - 1)
        $y = Get-Random -Minimum 1 -Maximum ($script:MazeHeight - 1)

        if ($Maze[$y][$x] -ne "#") {
            continue
        }

        $horizontal = (
            $x -gt 0 -and $x -lt ($script:MazeWidth - 1) -and
            $Maze[$y][$x - 1] -ne "#" -and
            $Maze[$y][$x + 1] -ne "#"
        )

        $vertical = (
            $y -gt 0 -and $y -lt ($script:MazeHeight - 1) -and
            $Maze[$y - 1][$x] -ne "#" -and
            $Maze[$y + 1][$x] -ne "#"
        )

        if ($horizontal -or $vertical) {
            $Maze[$y][$x] = "."
            $made++
        }
    }
}

function New-RandomMaze {
    $maze = New-BlankMaze

    $start = New-Position -X 1 -Y 1
    $maze[$start.Y][$start.X] = "."

    $stack = [System.Collections.Generic.Stack[object]]::new()
    $stack.Push($start)

    while ($stack.Count -gt 0) {
        $current = $stack.Peek()

        $neighbors = @(
            Get-UnvisitedMazeNeighbors `
                -Maze $maze `
                -X $current.X `
                -Y $current.Y
        )

        if ($neighbors.Count -eq 0) {
            [void]$stack.Pop()
            continue
        }

        $next = Get-Random -InputObject $neighbors

        $betweenX = [int](($current.X + $next.X) / 2)
        $betweenY = [int](($current.Y + $next.Y) / 2)

        $maze[$betweenY][$betweenX] = "."
        $maze[$next.Y][$next.X] = "."

        $stack.Push($next)
    }

    Add-RandomMazeOpenings -Maze $maze
    Add-PowerPellets -Maze $maze

    return $maze
}

function Add-PowerPellets {
    param([Parameter(Mandatory)]$Maze)

    $targets = @(
        (New-Position -X 1 -Y 1)
        (New-Position -X ($script:MazeWidth - 2) -Y 1)
        (New-Position -X 1 -Y ($script:MazeHeight - 2))
        (New-Position -X ($script:MazeWidth - 2) -Y ($script:MazeHeight - 2))
    )

    foreach ($target in $targets) {
        $nearest = Find-NearestWalkableCell -Maze $Maze -Target $target
        if ($null -ne $nearest) {
            $Maze[$nearest.Y][$nearest.X] = "O"
        }
    }
}

function Find-NearestWalkableCell {
    param(
        [Parameter(Mandatory)]$Maze,
        [Parameter(Mandatory)]$Target
    )

    $best = $null
    $bestDistance = [int]::MaxValue

    for ($y = 1; $y -lt ($script:MazeHeight - 1); $y++) {
        for ($x = 1; $x -lt ($script:MazeWidth - 1); $x++) {
            if ($Maze[$y][$x] -eq "#") {
                continue
            }

            $candidate = New-Position -X $x -Y $y
            $distance = Get-ManhattanDistance -First $candidate -Second $Target

            if ($distance -lt $bestDistance) {
                $best = $candidate
                $bestDistance = $distance
            }
        }
    }

    return $best
}

function Get-WalkableCells {
    param(
        [switch]$ExcludeActors,
        [switch]$ExcludePellets
    )

    $cells = [System.Collections.Generic.List[object]]::new()

    for ($y = 1; $y -lt ($script:MazeHeight - 1); $y++) {
        for ($x = 1; $x -lt ($script:MazeWidth - 1); $x++) {
            $cell = $script:Maze[$y][$x]

            if ($cell -eq "#") {
                continue
            }

            if ($ExcludePellets -and ($cell -eq "." -or $cell -eq "O")) {
                continue
            }

            $position = New-Position -X $x -Y $y

            if ($ExcludeActors) {
                if ($null -ne $script:PacMan -and (Test-SamePosition $position $script:PacMan)) {
                    continue
                }

                $occupied = $false
                foreach ($ghost in $script:Ghosts) {
                    if (Test-SamePosition $position $ghost.Position) {
                        $occupied = $true
                        break
                    }
                }

                if ($occupied) {
                    continue
                }
            }

            $cells.Add($position)
        }
    }

    return $cells.ToArray()
}

# ------------------------------------------------------------
# Wall rendering
# ------------------------------------------------------------

function Test-WallAt {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y
    )

    if (
        $X -lt 0 -or $X -ge $script:MazeWidth -or
        $Y -lt 0 -or $Y -ge $script:MazeHeight
    ) {
        return $false
    }

    return $script:Maze[$Y][$X] -eq "#"
}

function Get-WallCharacter {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y
    )

    $up    = Test-WallAt -X $X -Y ($Y - 1)
    $right = Test-WallAt -X ($X + 1) -Y $Y
    $down  = Test-WallAt -X $X -Y ($Y + 1)
    $left  = Test-WallAt -X ($X - 1) -Y $Y

    $mask = 0
    if ($up)    { $mask += 1 }
    if ($right) { $mask += 2 }
    if ($down)  { $mask += 4 }
    if ($left)  { $mask += 8 }

    switch ($mask) {
        0  { return [string]$U.Block }
        1  { return [string]$U.Vertical }
        2  { return [string]$U.Horizontal }
        3  { return [string]$U.BottomLeft }
        4  { return [string]$U.Vertical }
        5  { return [string]$U.Vertical }
        6  { return [string]$U.TopLeft }
        7  { return [string]$U.TeeRight }
        8  { return [string]$U.Horizontal }
        9  { return [string]$U.BottomRight }
        10 { return [string]$U.Horizontal }
        11 { return [string]$U.TeeUp }
        12 { return [string]$U.TopRight }
        13 { return [string]$U.TeeLeft }
        14 { return [string]$U.TeeDown }
        15 { return [string]$U.Cross }
        default { return [string]$U.Block }
    }
}

function Get-WallColor {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y
    )

    return [ConsoleColor]::Blue
}

# ------------------------------------------------------------
# Drawing
# ------------------------------------------------------------

function Draw-Cell {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y
    )

    $cell = $script:Maze[$Y][$X]

    switch ($cell) {
        "#" {
            # Draw the maze with Unicode box-drawing lines while retaining
            # two terminal columns for every logical maze cell.
            $junction = Get-WallCharacter -X $X -Y $Y
            $continuesRight = Test-WallAt -X ($X + 1) -Y $Y

            $wallText = if ($continuesRight) {
                $junction + [string]$U.Horizontal
            }
            else {
                $junction + " "
            }

            Write-Cell `
                -X $X -Y $Y `
                -Text $wallText `
                -ForegroundColor Blue
        }

        "." {
            Write-Cell `
                -X $X -Y $Y `
                -Text (" " + [string]$U.Pellet) `
                -ForegroundColor DarkYellow
        }

        "O" {
            # The red-circle emoji supplies its own red appearance.
            Write-Cell `
                -X $X -Y $Y `
                -Text ([string]$U.PowerPellet) `
                -ForegroundColor Red
        }

        default {
            Write-Cell `
                -X $X -Y $Y `
                -Text "  " `
                -ForegroundColor Black
        }
    }
}

function Draw-FullMaze {
    for ($y = 0; $y -lt $script:MazeHeight; $y++) {
        for ($x = 0; $x -lt $script:MazeWidth; $x++) {
            Draw-Cell -X $x -Y $y
        }
    }
}

function Draw-PacMan {
    # Alternate a closed yellow circle and an open-mouth face.
    $symbol = if (($Game.FrameNumber % 4) -lt 2) {
        [string]$U.PacClosed
    }
    else {
        [string]$U.PacOpen
    }

    Write-Cell `
        -X $script:PacMan.X `
        -Y $script:PacMan.Y `
        -Text $symbol `
        -ForegroundColor Yellow
}

function Draw-Ghosts {
    foreach ($ghost in $script:Ghosts) {
        if ($Game.PowerRemainingMs -gt 0) {
            # Flash white during the final two seconds of power mode.
            $nearEnd = $Game.PowerRemainingMs -le 2000
            $symbol = if ($nearEnd -and (($Game.FrameNumber % 4) -ge 2)) {
                [string]$U.FrightenedEnd
            }
            else {
                [string]$U.Frightened
            }

            Write-Cell `
                -X $ghost.Position.X `
                -Y $ghost.Position.Y `
                -Text $symbol `
                -ForegroundColor Blue
        }
        else {
            Write-Cell `
                -X $ghost.Position.X `
                -Y $ghost.Position.Y `
                -Text ([string]$U.Ghost) `
                -ForegroundColor $ghost.Color
        }
    }
}

function Draw-Fruit {
    if ($null -eq $Game.Fruit) {
        return
    }

    # Flash the fruit by alternating it with an empty cell.
    if (($Game.FrameNumber % 6) -ge 4) {
        Write-Cell `
            -X $Game.Fruit.Position.X `
            -Y $Game.Fruit.Position.Y `
            -Text "  "
        return
    }

    Write-Cell `
        -X $Game.Fruit.Position.X `
        -Y $Game.Fruit.Position.Y `
        -Text ([string]$U.Fruit) `
        -ForegroundColor Red
}

function Draw-Status {
    $y = $script:MazeHeight + 1
    $width = [Math]::Max(78, $script:ScreenMazeWidth)

    Write-At -X 0 -Y $y -Text (" " * $width)

    $powerText = if ($Game.PowerRemainingMs -gt 0) {
        " POWER:{0}s" -f [Math]::Ceiling($Game.PowerRemainingMs / 1000)
    }
    else {
        ""
    }

    $fruitText = if ($null -ne $Game.Fruit) {
        " FRUIT:{0}s" -f [Math]::Ceiling($Game.FruitRemainingMs / 1000)
    }
    else {
        ""
    }

    $status = "SCORE {0}   LIVES {1}   LEVEL {2}   PELLETS {3}{4}{5}" -f `
        $Game.Score,
        $Game.Lives,
        $Game.Level,
        $Game.PelletsRemaining,
        $powerText,
        $fruitText

    Write-At -X 0 -Y $y -Text $status -ForegroundColor Cyan

    Write-At -X 0 -Y ($y + 1) -Text (" " * $width)
    Write-At `
        -X 0 -Y ($y + 1) `
        -Text "MOVE: arrows or W/A/S/D   PAUSE: P   QUIT: Q or Esc" `
        -ForegroundColor Magenta
}

function Draw-FullScreen {
    Clear-Host
    Draw-FullMaze
    Draw-Fruit
    Draw-PacMan
    Draw-Ghosts
    Draw-Status
}

function Restore-PreviousPositions {
    Draw-Cell -X $script:PacManPrevious.X -Y $script:PacManPrevious.Y

    foreach ($ghost in $script:Ghosts) {
        Draw-Cell -X $ghost.PreviousPosition.X -Y $ghost.PreviousPosition.Y
    }

    if ($null -ne $Game.Fruit) {
        Draw-Fruit
    }
}

function Show-CenteredPopup {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string[]]$Lines,
        [ConsoleColor]$BorderColor = [ConsoleColor]::Yellow,
        [ConsoleColor]$TitleColor = [ConsoleColor]::White,
        [int]$DurationMs = 2000
    )

    $contentWidth = $Title.Length

    foreach ($line in $Lines) {
        if ($line.Length -gt $contentWidth) {
            $contentWidth = $line.Length
        }
    }

    $contentWidth += 4
    $boxWidth = $contentWidth + 2
    $boxHeight = $Lines.Count + 4

    $left = [Math]::Max(0, [int](($script:ScreenMazeWidth - $boxWidth) / 2))
    $top  = [Math]::Max(0, [int](($script:MazeHeight - $boxHeight) / 2))

    $topLine = [string]$U.TopLeft +
               ([string]$U.Horizontal * ($boxWidth - 2)) +
               [string]$U.TopRight

    $bottomLine = [string]$U.BottomLeft +
                  ([string]$U.Horizontal * ($boxWidth - 2)) +
                  [string]$U.BottomRight

    Write-At -X $left -Y $top -Text $topLine -ForegroundColor $BorderColor

    for ($row = 1; $row -lt ($boxHeight - 1); $row++) {
        Write-At `
            -X $left `
            -Y ($top + $row) `
            -Text ([string]$U.Vertical + (" " * ($boxWidth - 2)) + [string]$U.Vertical) `
            -ForegroundColor $BorderColor
    }

    Write-At `
        -X $left `
        -Y ($top + $boxHeight - 1) `
        -Text $bottomLine `
        -ForegroundColor $BorderColor

    $titleX = $left + [int](($boxWidth - $Title.Length) / 2)
    Write-At -X $titleX -Y ($top + 1) -Text $Title -ForegroundColor $TitleColor

    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]
        $lineX = $left + [int](($boxWidth - $line.Length) / 2)

        Write-At `
            -X $lineX `
            -Y ($top + 2 + $i) `
            -Text $line `
            -ForegroundColor White
    }

    try {
        [Console]::Beep(900, 80)
        [Console]::Beep(1200, 100)
    }
    catch {
        # Beep may not be available.
    }

    Start-Sleep -Milliseconds $DurationMs
    $script:ResetClock = $true
    Draw-FullScreen
}

# ------------------------------------------------------------
# Character placement
# ------------------------------------------------------------

function Get-FarthestWalkablePosition {
    param(
        [Parameter(Mandatory)]$From,
        [object[]]$Excluded = @()
    )

    $best = $null
    $bestDistance = -1

    for ($y = 1; $y -lt ($script:MazeHeight - 1); $y++) {
        for ($x = 1; $x -lt ($script:MazeWidth - 1); $x++) {
            if ($script:Maze[$y][$x] -eq "#") {
                continue
            }

            $candidate = New-Position -X $x -Y $y
            $skip = $false

            foreach ($excludedPosition in $Excluded) {
                if (Test-SamePosition $candidate $excludedPosition) {
                    $skip = $true
                    break
                }
            }

            if ($skip) {
                continue
            }

            $distance = Get-ManhattanDistance -First $candidate -Second $From

            if ($distance -gt $bestDistance) {
                $best = $candidate
                $bestDistance = $distance
            }
        }
    }

    return $best
}

function Reset-Characters {
    $Game.CurrentDirection = "Right"
    $Game.RequestedDirection = "Right"
    $Game.PowerRemainingMs = 0
    $Game.GhostCombo = 0

    $playerStart = Find-NearestWalkableCell `
        -Maze $script:Maze `
        -Target (New-Position -X 1 -Y 1)

    $script:PacMan = Copy-Position $playerStart
    $script:PacManPrevious = Copy-Position $playerStart

    $ghostPositions = [System.Collections.Generic.List[object]]::new()
    $reference = New-Position `
        -X ($script:MazeWidth - 2) `
        -Y ($script:MazeHeight - 2)

    for ($i = 0; $i -lt 4; $i++) {
        $position = Get-FarthestWalkablePosition `
            -From $script:PacMan `
            -Excluded $ghostPositions.ToArray()

        if ($null -eq $position) {
            $position = Find-NearestWalkableCell -Maze $script:Maze -Target $reference
        }

        $ghostPositions.Add($position)
        $reference = New-Position -X ($position.X - 2) -Y $position.Y
    }

    # All four ghosts use the same emoji. Their console colors and
    # movement personalities still distinguish them internally.
    $symbols = @(
        [string]$U.Ghost
        [string]$U.Ghost
        [string]$U.Ghost
        [string]$U.Ghost
    )

    $colors = @(
        [ConsoleColor]::Red,
        [ConsoleColor]::Magenta,
        [ConsoleColor]::Cyan,
        [ConsoleColor]::Green
    )

    $script:Ghosts = @()

    for ($i = 0; $i -lt 4; $i++) {
        $start = Copy-Position $ghostPositions[$i]

        $script:Ghosts += [PSCustomObject]@{
            Position         = Copy-Position $start
            PreviousPosition = Copy-Position $start
            Start            = Copy-Position $start
            Direction        = "Left"
            Symbol           = $symbols[$i]
            Color            = $colors[$i]
        }
    }
}

function Count-Pellets {
    $count = 0

    foreach ($row in $script:Maze) {
        foreach ($cell in $row) {
            if ($cell -eq "." -or $cell -eq "O") {
                $count++
            }
        }
    }

    return $count
}

function Initialize-Level {
    $script:Maze = New-RandomMaze

    $Game.Fruit = $null
    $Game.FruitRemainingMs = 0
    $Game.FruitStage1 = $false
    $Game.FruitStage2 = $false

    Reset-Characters

    # Clear pellets underneath starting characters.
    if ($script:Maze[$script:PacMan.Y][$script:PacMan.X] -ne "#") {
        $script:Maze[$script:PacMan.Y][$script:PacMan.X] = " "
    }

    foreach ($ghost in $script:Ghosts) {
        if ($script:Maze[$ghost.Position.Y][$ghost.Position.X] -ne "#") {
            $script:Maze[$ghost.Position.Y][$ghost.Position.X] = " "
        }
    }

    $Game.PelletsRemaining = Count-Pellets
    $Game.InitialPellets = $Game.PelletsRemaining

    Test-ConsoleSize
    Draw-FullScreen
}

function Test-ConsoleSize {
    $requiredWidth = [Math]::Max(80, $script:ScreenMazeWidth + 2)
    $requiredHeight = $script:MazeHeight + 5

    if (
        [Console]::WindowWidth -lt $requiredWidth -or
        [Console]::WindowHeight -lt $requiredHeight
    ) {
        Clear-Host
        Write-Host "The console window is too small." -ForegroundColor Yellow
        Write-Host
        Write-Host "Required: $requiredWidth columns x $requiredHeight rows"
        Write-Host "Current:  $([Console]::WindowWidth) columns x $([Console]::WindowHeight) rows"
        Write-Host
        Write-Host "Enlarge Windows Terminal and run the script again."
        throw "Console window is too small."
    }
}

# ------------------------------------------------------------
# Input
# ------------------------------------------------------------

function Read-PlayerInput {
    while ([Console]::KeyAvailable) {
        $key = [Console]::ReadKey($true)

        switch ($key.Key) {
            "UpArrow"    { $Game.RequestedDirection = "Up" }
            "W"          { $Game.RequestedDirection = "Up" }
            "DownArrow"  { $Game.RequestedDirection = "Down" }
            "S"          { $Game.RequestedDirection = "Down" }
            "LeftArrow"  { $Game.RequestedDirection = "Left" }
            "A"          { $Game.RequestedDirection = "Left" }
            "RightArrow" { $Game.RequestedDirection = "Right" }
            "D"          { $Game.RequestedDirection = "Right" }

            "P" {
                $Game.Paused = -not $Game.Paused

                if ($Game.Paused) {
                    Show-CenteredPopup `
                        -Title "PAUSED" `
                        -Lines @("Press P to continue") `
                        -BorderColor Cyan `
                        -DurationMs 600
                }
            }

            "Q"      { $Game.GameOver = $true }
            "Escape" { $Game.GameOver = $true }
        }
    }
}

# ------------------------------------------------------------
# Fruit bonuses
# ------------------------------------------------------------

function Get-FruitCatalog {
    return @(
        [PSCustomObject]@{
            Name   = "Cherry"
            Symbol = [string]$U.Fruit
            Color  = [ConsoleColor]::Red
            Points = 100
        },
        [PSCustomObject]@{
            Name   = "Orange"
            Symbol = [string]$U.Fruit
            Color  = [ConsoleColor]::DarkYellow
            Points = 300
        },
        [PSCustomObject]@{
            Name   = "Melon"
            Symbol = [string]$U.Fruit
            Color  = [ConsoleColor]::Green
            Points = 500
        },
        [PSCustomObject]@{
            Name   = "Apple"
            Symbol = [string]$U.Fruit
            Color  = [ConsoleColor]::Magenta
            Points = 700
        },
        [PSCustomObject]@{
            Name   = "Bell"
            Symbol = [string]$U.Fruit
            Color  = [ConsoleColor]::Yellow
            Points = 1000
        }
    )
}

function Spawn-Fruit {
    if ($null -ne $Game.Fruit) {
        return
    }

    $available = @(
        Get-WalkableCells -ExcludeActors -ExcludePellets
    )

    if ($available.Count -eq 0) {
        # If no empty corridor is available, allow a pellet cell.
        $available = @(
            Get-WalkableCells -ExcludeActors
        )
    }

    if ($available.Count -eq 0) {
        return
    }

    $fruitCatalog = @(Get-FruitCatalog)
    $maximumIndex = [Math]::Min($Game.Level, $fruitCatalog.Count) - 1

    if ($maximumIndex -lt 0) {
        $maximumIndex = 0
    }

    $fruit = $fruitCatalog[
        (Get-Random -Minimum 0 -Maximum ($maximumIndex + 1))
    ]

    $position = Get-Random -InputObject $available

    $Game.Fruit = [PSCustomObject]@{
        Name     = $fruit.Name
        Symbol   = $fruit.Symbol
        Color    = $fruit.Color
        Points   = $fruit.Points
        Position = Copy-Position $position
    }

    $Game.FruitRemainingMs = $Config.FruitDurationMs
    Draw-Fruit
}

function Update-Fruit {
    param([Parameter(Mandatory)][long]$ElapsedMs)

    $eaten = $Game.InitialPellets - $Game.PelletsRemaining

    if (
        -not $Game.FruitStage1 -and
        $eaten -ge [Math]::Floor($Game.InitialPellets * 0.25)
    ) {
        $Game.FruitStage1 = $true
        Spawn-Fruit
    }

    if (
        -not $Game.FruitStage2 -and
        $eaten -ge [Math]::Floor($Game.InitialPellets * 0.60)
    ) {
        $Game.FruitStage2 = $true
        Spawn-Fruit
    }

    if ($null -ne $Game.Fruit) {
        $Game.FruitRemainingMs -= $ElapsedMs

        if ($Game.FruitRemainingMs -le 0) {
            $oldPosition = Copy-Position $Game.Fruit.Position
            $Game.Fruit = $null
            $Game.FruitRemainingMs = 0
            Draw-Cell -X $oldPosition.X -Y $oldPosition.Y
        }
    }
}

function Test-FruitCollected {
    if ($null -eq $Game.Fruit) {
        return
    }

    if (Test-SamePosition $script:PacMan $Game.Fruit.Position) {
        $name = $Game.Fruit.Name
        $points = $Game.Fruit.Points
        $Game.Score += $points
        $Game.Fruit = $null
        $Game.FruitRemainingMs = 0

        Show-CenteredPopup `
            -Title "FRUIT BONUS" `
            -Lines @("$name collected", "+$points points") `
            -BorderColor Green `
            -TitleColor Yellow `
            -DurationMs 1000
    }
}

# ------------------------------------------------------------
# Pac-Man movement and pellets
# ------------------------------------------------------------

function Move-PacMan {
    $script:PacManPrevious = Copy-Position $script:PacMan

    $requested = Get-NextPosition `
        -Position $script:PacMan `
        -Direction $Game.RequestedDirection

    if (Test-Walkable $requested) {
        $Game.CurrentDirection = $Game.RequestedDirection
    }

    $next = Get-NextPosition `
        -Position $script:PacMan `
        -Direction $Game.CurrentDirection

    if (Test-Walkable $next) {
        $script:PacMan = $next
    }

    Collect-CurrentCell
    Test-FruitCollected
}

function Collect-CurrentCell {
    $cell = $script:Maze[$script:PacMan.Y][$script:PacMan.X]

    switch ($cell) {
        "." {
            $Game.Score += 10
            $Game.PelletsRemaining--
            $script:Maze[$script:PacMan.Y][$script:PacMan.X] = " "
        }

        "O" {
            $Game.Score += 50
            $Game.PelletsRemaining--
            $Game.PowerRemainingMs = $Config.PowerDurationMs
            $Game.GhostCombo = 0
            $script:Maze[$script:PacMan.Y][$script:PacMan.X] = " "

            # Reverse every ghost immediately so Pac-Man has a fair chance
            # to chase them after eating the power pellet.
            foreach ($ghost in $script:Ghosts) {
                $ghost.Direction = Get-OppositeDirection $ghost.Direction
            }

            Show-CenteredPopup `
                -Title "POWER PELLET" `
                -Lines @(
                    "Ghosts are now vulnerable",
                    "Chase and eat them",
                    "+50 points"
                ) `
                -BorderColor Yellow `
                -TitleColor Yellow `
                -DurationMs 1000
        }
    }
}

# ------------------------------------------------------------
# Ghost movement
# ------------------------------------------------------------

function Get-ValidGhostDirections {
    param([Parameter(Mandatory)]$Ghost)

    $directions = @("Up", "Down", "Left", "Right")
    $opposite = Get-OppositeDirection $Ghost.Direction
    $valid = [System.Collections.Generic.List[string]]::new()

    foreach ($direction in $directions) {
        $candidate = Get-NextPosition `
            -Position $Ghost.Position `
            -Direction $direction

        if (
            (Test-Walkable $candidate) -and
            $direction -ne $opposite
        ) {
            $valid.Add($direction)
        }
    }

    if ($valid.Count -eq 0) {
        foreach ($direction in $directions) {
            $candidate = Get-NextPosition `
                -Position $Ghost.Position `
                -Direction $direction

            if (Test-Walkable $candidate) {
                $valid.Add($direction)
            }
        }
    }

    return $valid.ToArray()
}

function Select-GhostDirection {
    param([Parameter(Mandatory)]$Ghost)

    $valid = @(Get-ValidGhostDirections $Ghost)

    if ($valid.Count -eq 0) {
        return $Ghost.Direction
    }

    if ((Get-Random -Minimum 0 -Maximum 100) -lt 18) {
        return Get-Random -InputObject $valid
    }

    $bestDirection = $valid[0]
    $bestDistance = $null

    foreach ($direction in $valid) {
        $candidate = Get-NextPosition `
            -Position $Ghost.Position `
            -Direction $direction

        $distance = Get-ManhattanDistance `
            -First $candidate `
            -Second $script:PacMan

        if ($Game.PowerRemainingMs -gt 0) {
            if ($null -eq $bestDistance -or $distance -gt $bestDistance) {
                $bestDistance = $distance
                $bestDirection = $direction
            }
        }
        else {
            if ($null -eq $bestDistance -or $distance -lt $bestDistance) {
                $bestDistance = $distance
                $bestDirection = $direction
            }
        }
    }

    return $bestDirection
}

function Move-Ghosts {
    # Frightened ghosts move at half speed, making them catchable.
    if (
        $Game.PowerRemainingMs -gt 0 -and
        ($Game.FrameNumber % 2) -ne 0
    ) {
        foreach ($ghost in $script:Ghosts) {
            $ghost.PreviousPosition = Copy-Position $ghost.Position
        }

        return
    }

    foreach ($ghost in $script:Ghosts) {
        $ghost.PreviousPosition = Copy-Position $ghost.Position
        $ghost.Direction = Select-GhostDirection $ghost

        $next = Get-NextPosition `
            -Position $ghost.Position `
            -Direction $ghost.Direction

        if (Test-Walkable $next) {
            $ghost.Position = $next
        }
    }
}

# ------------------------------------------------------------
# Collision handling
# ------------------------------------------------------------

function Test-GhostCollisions {
    foreach ($ghost in $script:Ghosts) {
        $sameCell = Test-SamePosition `
            -First $script:PacMan `
            -Second $ghost.Position

        $crossed = (
            (Test-SamePosition `
                -First $script:PacMan `
                -Second $ghost.PreviousPosition) -and
            (Test-SamePosition `
                -First $script:PacManPrevious `
                -Second $ghost.Position)
        )

        if (-not ($sameCell -or $crossed)) {
            continue
        }

        if ($Game.PowerRemainingMs -gt 0) {
            Eat-Ghost -Ghost $ghost

            # Report that a collision was handled so the main loop skips
            # moving the ghosts again during this same frame.
            return $true
        }

        Lose-Life
        return $true
    }

    return $false
}

function Eat-Ghost {
    param([Parameter(Mandatory)]$Ghost)

    # Arcade-style escalating score for multiple ghosts eaten
    # during one power-pellet period: 200, 400, 800, then 1600.
    $comboValues = @(200, 400, 800, 1600)
    $comboIndex = [Math]::Min(
        [int]$Game.GhostCombo,
        $comboValues.Count - 1
    )

    $points = $comboValues[$comboIndex]
    $Game.GhostCombo++
    $Game.Score += $points

    $oldPosition = Copy-Position $Ghost.Position

    $Ghost.Position = Copy-Position $Ghost.Start
    $Ghost.PreviousPosition = Copy-Position $Ghost.Start
    $Ghost.Direction = Get-OppositeDirection $Ghost.Direction

    Draw-Cell -X $oldPosition.X -Y $oldPosition.Y

    Show-CenteredPopup `
        -Title "GHOST EATEN" `
        -Lines @(
            "The ghost returned home",
            "+$points points",
            "Power mode is still active"
        ) `
        -BorderColor Magenta `
        -TitleColor Yellow `
        -DurationMs 1000
}

function Lose-Life {
    $Game.Lives--

    try {
        [Console]::Beep(300, 160)
        [Console]::Beep(220, 240)
    }
    catch {
        # Beep may not be available.
    }

    Show-CenteredPopup `
        -Title "PAC-MAN CAUGHT" `
        -Lines @(
            "One life lost",
            "Lives remaining: $($Game.Lives)"
        ) `
        -BorderColor Red `
        -TitleColor Red `
        -DurationMs 1500

    if ($Game.Lives -le 0) {
        $Game.GameOver = $true
        return
    }

    Reset-Characters
    Draw-FullScreen
}

# ------------------------------------------------------------
# Level progression and screens
# ------------------------------------------------------------

function Complete-Level {
    $Game.Score += 500
    $Game.Level++

    Show-CenteredPopup `
        -Title "LEVEL COMPLETE" `
        -Lines @(
            "+500 point bonus",
            "Generating a new maze"
        ) `
        -BorderColor Green `
        -TitleColor Yellow `
        -DurationMs 1800

    Initialize-Level
}

function Show-StartScreen {
    Clear-Host
    [Console]::CursorVisible = $false

    $title = "PAC-MAN"
    $subtitle = "PowerShell Emoji Edition"
    $prompt = "Press any key to start"

    $width = [Math]::Max(80, $script:ScreenMazeWidth + 2)
    $centerTitle = [Math]::Max(0, [int](($width - $title.Length) / 2))
    $centerSubtitle = [Math]::Max(0, [int](($width - $subtitle.Length) / 2))
    $centerPrompt = [Math]::Max(0, [int](($width - $prompt.Length) / 2))

    Write-At -X $centerTitle -Y 2 -Text $title -ForegroundColor Yellow
    Write-At -X $centerSubtitle -Y 4 -Text $subtitle -ForegroundColor Cyan

    $trackY = 8
    $trackLeft = 4
    $trackRight = [Math]::Max($trackLeft + 36, $width - 8)
    $trackWidth = $trackRight - $trackLeft

    Write-At -X $trackLeft -Y ($trackY - 1) -Text (([string]$U.Horizontal) * $trackWidth) -ForegroundColor Blue
    Write-At -X $trackLeft -Y ($trackY + 1) -Text (([string]$U.Horizontal) * $trackWidth) -ForegroundColor Blue

    $frame = 0
    $pacX = $trackLeft + 2

    while (-not [Console]::KeyAvailable) {
        Write-At -X $trackLeft -Y $trackY -Text (" " * $trackWidth)

        # Pac-Man alternates between closed and open-mouth emoji.
        $pac = if (($frame % 4) -lt 2) {
            [string]$U.PacClosed
        }
        else {
            [string]$U.PacOpen
        }

        Write-At -X $pacX -Y $trackY -Text $pac -ForegroundColor Yellow

        # Three ghosts stay ahead of Pac-Man as he chases them.
        for ($g = 0; $g -lt 3; $g++) {
            $ghostX = $pacX + 10 + ($g * 6)
            if ($ghostX -lt ($trackRight - 2)) {
                Write-At `
                    -X $ghostX `
                    -Y $trackY `
                    -Text ([string]$U.Ghost) `
                    -ForegroundColor Magenta
            }
        }

        # Pellets appear along the lane.
        for ($dotX = $trackLeft + 4; $dotX -lt ($trackRight - 2); $dotX += 4) {
            if ([Math]::Abs($dotX - $pacX) -gt 3) {
                Write-At -X $dotX -Y $trackY -Text ([string][char]0x00B7) -ForegroundColor DarkYellow
            }
        }

        Write-At -X $centerPrompt -Y 13 -Text $prompt -ForegroundColor White

        Start-Sleep -Milliseconds 90

        $pacX += 2

        # Restart the chase after it crosses the screen.
        if ($pacX -gt ($trackRight - 28)) {
            $pacX = $trackLeft + 2
        }

        $frame++
    }

    [void][Console]::ReadKey($true)
    Clear-Host
}

function Show-GameOver {
    Clear-Host
    [Console]::ForegroundColor = [ConsoleColor]::Yellow

    Write-Host
    Write-Host ("  " + [string]$U.TopLeft + ([string]$U.Horizontal * 38) + [string]$U.TopRight)
    Write-Host ("  " + [string]$U.Vertical + "         GAME OVER                    " + [string]$U.Vertical)
    Write-Host ("  " + [string]$U.TeeRight + ([string]$U.Horizontal * 38) + [string]$U.TeeLeft)
    Write-Host ("  " + [string]$U.Vertical + ("  Final score: {0,-23}" -f $Game.Score) + [string]$U.Vertical)
    Write-Host ("  " + [string]$U.Vertical + ("  Level reached: {0,-21}" -f $Game.Level) + [string]$U.Vertical)
    Write-Host ("  " + [string]$U.Vertical + "                                      " + [string]$U.Vertical)
    Write-Host ("  " + [string]$U.Vertical + "        Press any key to exit         " + [string]$U.Vertical)
    Write-Host ("  " + [string]$U.BottomLeft + ([string]$U.Horizontal * 38) + [string]$U.BottomRight)

    [Console]::ReadKey($true) | Out-Null
}

# ------------------------------------------------------------
# Main game loop
# ------------------------------------------------------------

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$lastFrameTime = 0L

try {
    Show-StartScreen
    Initialize-Level

    $lastFrameTime = $stopwatch.ElapsedMilliseconds

    while (-not $Game.GameOver) {
        $now = $stopwatch.ElapsedMilliseconds
        $elapsed = $now - $lastFrameTime
        $lastFrameTime = $now

        Read-PlayerInput

        if ($Game.GameOver) {
            break
        }

        if ($Game.Paused) {
            Start-Sleep -Milliseconds 25
            continue
        }

        if ($Game.PowerRemainingMs -gt 0) {
            $Game.PowerRemainingMs -= $elapsed

            if ($Game.PowerRemainingMs -le 0) {
                $Game.PowerRemainingMs = 0
                $Game.GhostCombo = 0
            }
        }

        Update-Fruit -ElapsedMs $elapsed

        $Game.FrameNumber++

        # Move the actors first. Each movement function records the exact
        # position occupied during the preceding frame.
        Move-PacMan

        if (Test-GhostCollisions) {
            if ($Game.GameOver) {
                break
            }

            if ($script:ResetClock) {
                $lastFrameTime = $stopwatch.ElapsedMilliseconds
                $script:ResetClock = $false
            }

            continue
        }

        # Ghosts move every frame, but their direction includes some randomness.
        Move-Ghosts

        if (Test-GhostCollisions) {
            if ($Game.GameOver) {
                break
            }

            if ($script:ResetClock) {
                $lastFrameTime = $stopwatch.ElapsedMilliseconds
                $script:ResetClock = $false
            }

            continue
        }

        # Clear the cells occupied in the preceding frame only after the
        # new positions have been recorded. Restoring before movement caused
        # Pac-Man's one-frame-old position to remain visible as a duplicate.
        Restore-PreviousPositions

        Draw-Fruit
        Draw-PacMan
        Draw-Ghosts
        Draw-Status

        if ($Game.PelletsRemaining -le 0) {
            Complete-Level
            $lastFrameTime = $stopwatch.ElapsedMilliseconds
            $script:ResetClock = $false
            continue
        }

        if ($script:ResetClock) {
            $lastFrameTime = $stopwatch.ElapsedMilliseconds
            $script:ResetClock = $false
        }

        $delay = [Math]::Max(
            $Config.MinimumDelayMs,
            $Config.BaseFrameDelayMs - (($Game.Level - 1) * 7)
        )

        Start-Sleep -Milliseconds $delay
    }

    Show-GameOver
}
catch {
    [Console]::ResetColor()
    [Console]::CursorVisible = $true

    Write-Host
    Write-Host "The game stopped because of an error:" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Yellow
}
finally {
    $stopwatch.Stop()
    [Console]::ResetColor()
    [Console]::CursorVisible = $true
}