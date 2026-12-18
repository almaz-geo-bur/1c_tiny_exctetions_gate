package main

// «Поддонный мир». Груз занимает от двух до пяти мест.
// Координаты отсчитываются от верхнего левого угла груза.
const (
	rackW = 11
	rackH = 14
)

type palletCell struct{ x, y int }
type cargo []palletCell

var shipments = [...]cargo{
	{{0, 0}, {1, 0}},
	{{0, 0}, {0, 1}, {1, 1}},
	{{0, 0}, {1, 0}, {2, 0}},
	{{0, 0}, {1, 0}, {0, 1}, {1, 1}},
	{{0, 0}, {2, 0}, {0, 1}, {1, 1}, {2, 1}},
	{{1, 0}, {0, 1}, {1, 1}, {2, 1}, {1, 2}},
	{{0, 0}, {1, 0}, {2, 0}, {3, 0}},
}

type stackGame struct {
	bins             [rackH][rackW]int
	load             cargo
	x, y, kind, next int
	layers, elapsed  int
	bag              []int
}

func (s *stackGame) take(g *arcadeGame) int {
	if len(s.bag) == 0 {
		s.bag = g.rng.Perm(len(shipments))
	}
	k := s.bag[0]
	s.bag = s.bag[1:]
	return k
}

func (s *stackGame) spawn(g *arcadeGame) {
	if s.load == nil {
		s.next = s.take(g)
	}
	s.kind, s.next = s.next, s.take(g)
	s.load = shipments[s.kind]
	s.elapsed, s.y = 0, 0
	right := 0
	for _, c := range s.load {
		right = max(right, c.x)
	}
	s.x = (rackW - 1 - right) / 2
	if !s.fits(s.load, s.x, 0) {
		g.triggerGameOver("Склад полон. По учёту ещё 40 мест.")
	}
}

func (s *stackGame) fits(load cargo, x, y int) bool {
	for _, c := range load {
		col, row := x+c.x, y+c.y
		if col < 0 || col >= rackW || row < 0 || row >= rackH || s.bins[row][col] != 0 {
			return false
		}
	}
	return true
}

func (s *stackGame) rotate() {
	bottom := 0
	for _, c := range s.load {
		bottom = max(bottom, c.y)
	}
	turned := make(cargo, len(s.load))
	for i, c := range s.load {
		turned[i] = palletCell{bottom - c.y, c.x}
	}
	// Вплотную к стене сдвигаем груз ровно настолько, чтобы он вошёл.
	x := min(s.x, rackW-1-bottom)
	if s.fits(turned, x, s.y) {
		s.load, s.x = turned, x
	}
}

func (s *stackGame) landing() int {
	y := s.y
	for s.fits(s.load, s.x, y+1) {
		y++
	}
	return y
}

func (s *stackGame) settle(g *arcadeGame) {
	for _, c := range s.load {
		s.bins[s.y+c.y][s.x+c.x] = s.kind + 1
	}
	write := rackH - 1
	for row := rackH - 1; row >= 0; row-- {
		for _, box := range s.bins[row] {
			if box == 0 {
				s.bins[write] = s.bins[row]
				write--
				break
			}
		}
	}
	n := write + 1
	clear(s.bins[:n])
	g.addScore(5 + 100*n*n*g.wave)
	if n > 0 {
		s.layers += n
		g.wave = 1 + s.layers/5
		if n > 1 {
			g.setToast("Опт! Бухгалтерия в восторге.", 28)
		} else {
			g.setToast("Ряд отгружен. Акт потерян.", 25)
		}
	}
	s.spawn(g)
}

func (s *stackGame) step(g *arcadeGame) {
	s.elapsed++
	if s.elapsed >= max(3, 14-g.wave) {
		s.key(g, "down")
	}
}

func (s *stackGame) key(g *arcadeGame, k string) {
	switch k {
	case "left", "a":
		if s.fits(s.load, s.x-1, s.y) {
			s.x--
		}
	case "right", "d":
		if s.fits(s.load, s.x+1, s.y) {
			s.x++
		}
	case "up", "w":
		s.rotate()
	case "down", "s":
		s.elapsed = 0
		if s.fits(s.load, s.x, s.y+1) {
			s.y++
		} else {
			s.settle(g)
		}
	case "space":
		s.y = s.landing()
		s.settle(g)
	}
}
