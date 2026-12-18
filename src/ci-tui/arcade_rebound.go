package main

// «Бой тары». Один ящик занимает четыре знакоместа по горизонтали.
const (
	yardW      = 48
	yardH      = 13
	crateW     = 4
	batHalf    = 5
	reinforced = 2
	explosive  = 3
)

type reboundGame struct {
	crates                  [4][yardW / crateW]int
	left, bat, x, y, dx, dy int
	flying, glancing        bool
	elapsed                 int
}

func (b *reboundGame) build(g *arcadeGame) {
	b.left = 0
	for row := range b.crates {
		for col := range b.crates[row] {
			d := min(col, len(b.crates[row])-1-col)
			kind := 1
			switch {
			case (row+d+g.wave)%6 == 0:
				kind = explosive
			case g.wave%3 == 2 && (row+d)%4 == 0, g.wave%3 == 0 && row == d:
				kind = 0
			case row < min(g.wave-1, 2) && d%2 == 0:
				kind = reinforced
			}
			b.crates[row][col] = kind
			if kind != 0 {
				b.left++
			}
		}
	}
	b.bat = yardW / 2
	b.serve()
}

func (b *reboundGame) serve() {
	b.flying, b.glancing = false, false
	b.x, b.y = b.bat, yardH-2
	b.dx, b.dy = 1, -1
	b.elapsed = 0
}

func (b *reboundGame) key(k string) {
	switch k {
	case "left", "a":
		b.bat = max(batHalf, b.bat-3)
		if !b.flying {
			b.dx = -1
		}
	case "right", "d":
		b.bat = min(yardW-1-batHalf, b.bat+3)
		if !b.flying {
			b.dx = 1
		}
	case "space", "enter", "up", "w":
		b.flying = true
	}
	if !b.flying {
		b.x = b.bat
	}
}

func (b *reboundGame) hit(g *arcadeGame, col, row int) bool {
	if col < 0 || col >= len(b.crates[0]) || row < 0 || row >= len(b.crates) {
		return false
	}
	kind := b.crates[row][col]
	if kind == 0 {
		return false
	}
	if kind == reinforced {
		b.crates[row][col] = 1
		g.addScore(5)
		return true
	}
	b.crates[row][col] = 0
	b.left--
	g.addScore(20 * g.wave)
	if kind == explosive {
		g.setToast("Списали целой партией!", 23)
		b.hit(g, col-1, row)
		b.hit(g, col+1, row)
		b.hit(g, col, row-1)
		b.hit(g, col, row+1)
	}
	return true
}

// Раздельные шаги по осям исключают пролёт сквозь ящик при косом ударе.
func (b *reboundGame) horizontal(g *arcadeGame) {
	nx := b.x + b.dx
	if nx < 0 || nx >= yardW || b.hit(g, nx/crateW, b.y-1) {
		b.dx = -b.dx
	} else {
		b.x = nx
	}
}

func (b *reboundGame) step(g *arcadeGame) {
	if !b.flying {
		return
	}
	b.elapsed++
	b.horizontal(g)
	if b.glancing && b.elapsed%2 == 0 {
		b.horizontal(g)
	}
	// Постепенно разгоняем мяч с одного вертикального шага за два кадра.
	rate := min(8, 4+g.wave-1)
	if b.elapsed*rate/8 != (b.elapsed-1)*rate/8 {
		ny := b.y + b.dy
		switch {
		case ny < 0 || b.hit(g, b.x/crateW, ny-1):
			b.dy = -b.dy
		case ny == yardH-1:
			offset := b.x - b.bat
			if offset < -batHalf || offset > batHalf {
				g.lives--
				if g.lives == 0 {
					g.triggerGameOver("В акте указано «само упало».")
					return
				}
				b.serve()
				return
			}
			b.dy = -1
			if offset < 0 {
				b.dx = -1
			} else if offset > 0 {
				b.dx = 1
			}
			b.glancing = offset <= -3 || offset >= 3
		default:
			b.y = ny
		}
	}
	if b.left == 0 {
		g.wave++
		g.addScore(150)
		b.build(g)
		g.setToast("Тара кончилась. Привезли ещё.", 32)
	}
}
