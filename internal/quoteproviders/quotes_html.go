package quoteproviders

import (
	"strings"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

func quoteHTMLRowCells(row *html.Node) []*html.Node {
	var cells []*html.Node
	for cell := range row.ChildNodes() {
		if cell.DataAtom == atom.Th || cell.DataAtom == atom.Td {
			cells = append(cells, cell)
		}
	}
	return cells
}

func quoteHTMLAttribute(node *html.Node, key string) string {
	for _, attr := range node.Attr {
		if attr.Key == key {
			return attr.Val
		}
	}
	return ""
}

func quoteHTMLText(node *html.Node) string {
	var value strings.Builder
	for child := range node.Descendants() {
		if child.Type == html.TextNode {
			value.WriteString(child.Data)
		}
	}
	return strings.TrimSpace(value.String())
}
