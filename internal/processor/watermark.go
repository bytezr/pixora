package processor

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"math/rand"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"text/template"
	"time"

	"github.com/disintegration/imaging"
	"github.com/fogleman/gg"
	"github.com/rwcarlsen/goexif/exif"
	"github.com/xiaoheiwowo/xpix/internal/config"
)

// WatermarkOptions 水印选项
type WatermarkOptions struct {
	Text     string
	Image    string
	Position string
	Opacity  float64
}

// ExifData EXIF 数据结构，用于模板变量
type ExifData struct {
	// 相机信息
	Make      string // 相机品牌
	Model     string // 相机型号
	LensModel string // 镜头型号

	// 拍摄参数
	DateTime      string    // 拍摄时间（默认格式：2006-01-02 15:04:05）
	DateTimeRaw   time.Time // 拍摄时间原始值（用于自定义格式化）
	ISO           string    // ISO 感光度
	FNumber       string    // 光圈值
	ExposureTime  string    // 快门速度
	FocalLength   string    // 焦距
	ExposureBias  string    // 曝光补偿

	// 图像信息
	Width       string // 图像宽度
	Height      string // 图像高度
	Orientation string // 方向

	// GPS 信息
	Latitude  string // 纬度
	Longitude string // 经度

	// 其他
	Software string // 编辑软件
	FileName string // 文件名
}

// Watermark 添加水印
func Watermark(inputPath, outputPath string, opts WatermarkOptions) error {
	// 打开图像
	img, err := imaging.Open(inputPath)
	if err != nil {
		return fmt.Errorf("无法打开图像: %w", err)
	}

	var result image.Image

	// 根据类型处理水印
	if opts.Text != "" {
		// 如果文本包含模板语法，解析模板
		text := opts.Text
		if strings.Contains(text, "{{") {
			exifData, err := extractExifData(inputPath)
			if err != nil {
				// EXIF 解析失败不影响水印添加，只是模板变量无法使用
				fmt.Printf("⚠️  无法读取 EXIF 数据: %v\n", err)
			}
			text, err = renderTemplate(text, exifData)
			if err != nil {
				return fmt.Errorf("模板解析失败: %w", err)
			}
		}
		opts.Text = text
		result = addTextWatermark(img, opts)
	} else if opts.Image != "" {
		result, err = addImageWatermark(img, opts)
		if err != nil {
			return err
		}
	} else {
		return fmt.Errorf("请指定文字水印 (--text) 或图片水印 (--image)")
	}

	// 保存结果
	if err := imaging.Save(result, outputPath); err != nil {
		return fmt.Errorf("无法保存图像: %w", err)
	}

	fmt.Printf("✅ 图像已保存至: %s\n", outputPath)
	return nil
}

func addTextWatermark(img image.Image, opts WatermarkOptions) image.Image {
	bounds := img.Bounds()
	dc := gg.NewContext(bounds.Dx(), bounds.Dy())
	dc.DrawImage(img, 0, 0)

	// 获取配置
	cfg := config.Get()

	// 计算字体大小
	fontSize := float64(bounds.Dx()) * cfg.Watermark.FontSize

	// 加载字体（使用固定字体路径）
	home, err := os.UserHomeDir()
	if err != nil {
		fmt.Printf("⚠️  无法获取用户目录: %v\n", err)
		return img
	}

	fontPath := home + "/Library/Fonts/CaskaydiaMonoNerdFont-Regular.ttf"

	if err := dc.LoadFontFace(fontPath, fontSize); err != nil {
		fmt.Printf("⚠️  无法加载字体 %s: %v\n", fontPath, err)
		fmt.Println("⚠️  请将字体文件放置到 ~/Library/Fonts/CaskaydiaMonoNerdFont-Regular.ttf")
		return img
	}

	// 使用配置的透明度（如果命令行未指定）
	opacity := opts.Opacity
	if opacity == 0 {
		opacity = cfg.Watermark.Opacity
	}

	// 解析颜色
	textColor := parseColor(cfg.Watermark.Color, opacity)
	dc.SetColor(textColor)

	// 使用配置的位置和边距
	position := opts.Position
	if position == "" {
		position = cfg.Watermark.Position
	}

	// 计算位置
	margin := float64(cfg.Watermark.Margin)
	x, y := calculateTextPosition(bounds.Dx(), bounds.Dy(), position, margin)

	// 绘制文字（支持 Unicode 和 Emoji）
	dc.DrawStringAnchored(opts.Text, x, y, 0.5, 0.5)

	return dc.Image()
}

// parseColor 解析颜色字符串（支持 #RRGGBB 格式）
func parseColor(colorStr string, opacity float64) color.Color {
	// 移除 # 前缀
	colorStr = strings.TrimPrefix(colorStr, "#")

	// 默认白色
	if colorStr == "" {
		return color.RGBA{R: 255, G: 255, B: 255, A: uint8(opacity * 255)}
	}

	// 解析十六进制颜色
	var r, g, b uint8 = 255, 255, 255

	if len(colorStr) == 6 {
		if val, err := strconv.ParseUint(colorStr[0:2], 16, 8); err == nil {
			r = uint8(val)
		}
		if val, err := strconv.ParseUint(colorStr[2:4], 16, 8); err == nil {
			g = uint8(val)
		}
		if val, err := strconv.ParseUint(colorStr[4:6], 16, 8); err == nil {
			b = uint8(val)
		}
	}

	return color.RGBA{R: r, G: g, B: b, A: uint8(opacity * 255)}
}

// calculateTextPosition 计算文字位置
func calculateTextPosition(width, height int, position string, margin float64) (float64, float64) {
	switch position {
	case "top-left":
		return margin, margin
	case "top-right":
		return float64(width) - margin, margin
	case "bottom-left":
		return margin, float64(height) - margin
	case "bottom-right":
		return float64(width) - margin, float64(height) - margin
	case "center":
		return float64(width) / 2, float64(height) / 2
	case "bottom-center":
		return float64(width) / 2, float64(height) - margin
	case "top-center":
		return float64(width) / 2, margin
	default:
		return float64(width) / 2, float64(height) - margin
	}
}

func addImageWatermark(img image.Image, opts WatermarkOptions) (image.Image, error) {
	// 打开水印图像
	watermark, err := imaging.Open(opts.Image)
	if err != nil {
		return nil, fmt.Errorf("无法打开水印图像: %w", err)
	}

	bounds := img.Bounds()

	// 调整水印大小（最大为原图的 1/5）
	maxSize := bounds.Dx() / 5
	if watermark.Bounds().Dx() > maxSize {
		watermark = imaging.Resize(watermark, maxSize, 0, imaging.Lanczos)
	}

	// 调整透明度
	watermark = adjustOpacity(watermark, opts.Opacity)

	// 计算位置
	x, y := calculateImagePosition(bounds.Dx(), bounds.Dy(), watermark.Bounds().Dx(), watermark.Bounds().Dy(), opts.Position)

	// 合成
	result := imaging.Overlay(img, watermark, image.Pt(x, y), 1.0)

	return result, nil
}

func calculateImagePosition(imgWidth, imgHeight, wmWidth, wmHeight int, position string) (int, int) {
	margin := 20
	switch position {
	case "top-left":
		return margin, margin
	case "top-right":
		return imgWidth - wmWidth - margin, margin
	case "bottom-left":
		return margin, imgHeight - wmHeight - margin
	case "bottom-right":
		return imgWidth - wmWidth - margin, imgHeight - wmHeight - margin
	case "center":
		return (imgWidth - wmWidth) / 2, (imgHeight - wmHeight) / 2
	case "bottom-center":
		return (imgWidth - wmWidth) / 2, imgHeight - wmHeight - margin
	case "top-center":
		return (imgWidth - wmWidth) / 2, margin
	default:
		return (imgWidth - wmWidth) / 2, imgHeight - wmHeight - margin
	}
}

// adjustOpacity 调整图像透明度
func adjustOpacity(img image.Image, opacity float64) image.Image {
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	// 遍历每个像素，调整 alpha 通道
	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			c := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)
			c.A = uint8(float64(c.A) * opacity)
			dst.Set(x, y, c)
		}
	}

	return dst
}

// extractExifData 从图像文件提取 EXIF 数据
func extractExifData(imagePath string) (ExifData, error) {
	data := ExifData{}

	// 设置文件名
	data.FileName = filepath.Base(imagePath)

	// 打开文件
	file, err := os.Open(imagePath)
	if err != nil {
		return data, err
	}
	defer file.Close()

	// 解析 EXIF 数据
	exifData, err := exif.Decode(file)
	if err != nil {
		return data, err
	}

	// 提取相机信息
	if make, err := exifData.Get(exif.Make); err == nil {
		data.Make = formatExifValue(make)
	}
	if model, err := exifData.Get(exif.Model); err == nil {
		data.Model = formatExifValue(model)
	}
	if lens, err := exifData.Get(exif.LensModel); err == nil {
		data.LensModel = formatExifValue(lens)
	}

	// 提取拍摄参数
	if dateTime, err := exifData.DateTime(); err == nil {
		data.DateTimeRaw = dateTime
		data.DateTime = dateTime.Format("2006-01-02 15:04:05")
	}
	if iso, err := exifData.Get(exif.ISOSpeedRatings); err == nil {
		data.ISO = formatExifValue(iso)
	}
	if fNumber, err := exifData.Get(exif.FNumber); err == nil {
		data.FNumber = formatExifValue(fNumber)
	}
	if expTime, err := exifData.Get(exif.ExposureTime); err == nil {
		data.ExposureTime = formatExifValue(expTime)
	}
	if focalLength, err := exifData.Get(exif.FocalLength); err == nil {
		data.FocalLength = formatExifValue(focalLength)
	}
	if expBias, err := exifData.Get(exif.ExposureBiasValue); err == nil {
		data.ExposureBias = formatExifValue(expBias)
	}

	// 提取图像信息
	if width, err := exifData.Get(exif.PixelXDimension); err == nil {
		data.Width = formatExifValue(width)
	}
	if height, err := exifData.Get(exif.PixelYDimension); err == nil {
		data.Height = formatExifValue(height)
	}
	if orientation, err := exifData.Get(exif.Orientation); err == nil {
		data.Orientation = formatExifValue(orientation)
	}

	// 提取 GPS 信息
	lat, lon, err := exifData.LatLong()
	if err == nil {
		data.Latitude = fmt.Sprintf("%.6f", lat)
		data.Longitude = fmt.Sprintf("%.6f", lon)
	}

	// 提取软件信息
	if software, err := exifData.Get(exif.Software); err == nil {
		data.Software = formatExifValue(software)
	}

	return data, nil
}

// renderTemplate 使用 Go template 渲染文本
func renderTemplate(text string, data ExifData) (string, error) {
	// 创建模板并添加自定义函数
	funcMap := template.FuncMap{
		"formatDateTime": formatDateTimeFunc,
		"now":            nowFunc,
		"random":         randomFunc,
		"randomInt":      randomIntFunc,
		"nextId":         nextIdFunc,
		"currentId":      currentIdFunc,
		"upper":          strings.ToUpper,
		"lower":          strings.ToLower,
		"trim":           strings.TrimSpace,
		"trimPrefix":     strings.TrimPrefix,
		"trimSuffix":     strings.TrimSuffix,
		"replace":        strings.ReplaceAll,
		"contains":        strings.Contains,
		"hasPrefix":      strings.HasPrefix,
		"hasSuffix":      strings.HasSuffix,
	}
	
	tmpl, err := template.New("watermark").Funcs(funcMap).Parse(text)
	if err != nil {
		return "", err
	}

	var buf bytes.Buffer
	if err := tmpl.Execute(&buf, data); err != nil {
		return "", err
	}

	return buf.String(), nil
}

// formatDateTimeFunc 格式化日期时间的模板函数
// 用法：{{formatDateTime .DateTimeRaw "2006-01-02"}}
// 如果时间为零值，返回空字符串
func formatDateTimeFunc(t time.Time, layout string) string {
	if t.IsZero() {
		return ""
	}
	return t.Format(layout)
}

// nowFunc 返回当前时间
// 用法：{{now}} 或 {{formatDateTime (now) "2006-01-02 15:04:05"}}
func nowFunc() time.Time {
	return time.Now()
}

// randomFunc 生成 0 到 max 之间的随机整数（包含 max）
// 用法：{{random 100}} 生成 0-100 之间的随机数
func randomFunc(max int) int {
	if max <= 0 {
		return 0
	}
	return rand.Intn(max + 1)
}

// randomIntFunc 生成 min 到 max 之间的随机整数（包含 min 和 max）
// 用法：{{randomInt 1 100}} 生成 1-100 之间的随机数
func randomIntFunc(min, max int) int {
	if min > max {
		min, max = max, min
	}
	if min == max {
		return min
	}
	return rand.Intn(max-min+1) + min
}

// idManager ID 管理器，用于自增 ID
// TODO: 当前实现将 ID 存储在配置目录中，这种方式不够优雅。
// 未来优化方向：
//   1. 考虑使用 XDG_DATA_HOME 或应用数据目录（而非配置目录）存储运行时数据
//   2. 或者使用数据库（如 SQLite）存储更复杂的状态信息
//   3. 支持多个命名空间/前缀的独立 ID 序列
type idManager struct {
	mu       sync.Mutex
	idPath   string
	lastID   int64
	initialized bool
}

var globalIDManager = &idManager{}

// getIdPath 获取 ID 文件路径
// TODO: 当前使用配置目录存储数据，未来应改为使用数据目录（XDG_DATA_HOME）
func getIdPath() string {
	// 使用与配置相同的目录结构
	// TODO: 应该使用 XDG_DATA_HOME 或 ~/.local/share/xpix/ 来存储运行时数据
	if xdgConfig := os.Getenv("XDG_CONFIG_HOME"); xdgConfig != "" {
		return filepath.Join(xdgConfig, "xpix", "id.json")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, ".config", "xpix", "id.json")
}

// loadIDUnsafe 从文件加载 ID（不获取锁，调用者必须已持有锁）
func (m *idManager) loadIDUnsafe() error {
	if m.initialized {
		return nil
	}

	m.idPath = getIdPath()
	if m.idPath == "" {
		return fmt.Errorf("无法获取用户目录")
	}

	// 确保目录存在
	dir := filepath.Dir(m.idPath)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return fmt.Errorf("创建配置目录失败: %w", err)
	}

	// 读取文件
	data := struct {
		ID int64 `json:"id"`
	}{}

	if _, err := os.Stat(m.idPath); err == nil {
		// 文件存在，读取
		content, err := os.ReadFile(m.idPath)
		if err != nil {
			return fmt.Errorf("读取 ID 文件失败: %w", err)
		}
		if err := json.Unmarshal(content, &data); err != nil {
			// 如果解析失败，尝试作为纯数字读取（向后兼容）
			if id, err := strconv.ParseInt(strings.TrimSpace(string(content)), 10, 64); err == nil {
				data.ID = id
			} else {
				return fmt.Errorf("解析 ID 文件失败: %w", err)
			}
		}
		m.lastID = data.ID
	} else {
		// 文件不存在，从 0 开始
		m.lastID = 0
	}

	m.initialized = true
	return nil
}

// loadID 从文件加载 ID（公共方法，会获取锁）
func (m *idManager) loadID() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.loadIDUnsafe()
}

// saveIDUnsafe 保存 ID 到文件（不获取锁，调用者必须已持有锁）
func (m *idManager) saveIDUnsafe() error {
	if !m.initialized {
		if err := m.loadIDUnsafe(); err != nil {
			return err
		}
	}

	data := struct {
		ID int64 `json:"id"`
	}{
		ID: m.lastID,
	}

	content, err := json.MarshalIndent(data, "", "  ")
	if err != nil {
		return fmt.Errorf("序列化 ID 失败: %w", err)
	}

	if err := os.WriteFile(m.idPath, content, 0644); err != nil {
		return fmt.Errorf("保存 ID 文件失败: %w", err)
	}

	return nil
}

// saveID 保存 ID 到文件（公共方法，会获取锁）
func (m *idManager) saveID() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.saveIDUnsafe()
}

// getNextID 获取下一个 ID（自增）
func (m *idManager) getNextID() (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	if !m.initialized {
		if err := m.loadIDUnsafe(); err != nil {
			return 0, err
		}
	}

	m.lastID++
	if err := m.saveIDUnsafe(); err != nil {
		// 保存失败，回退 ID
		m.lastID--
		return 0, err
	}

	return m.lastID, nil
}

// getCurrentID 获取当前 ID（不自增）
func (m *idManager) getCurrentID() (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	if !m.initialized {
		if err := m.loadIDUnsafe(); err != nil {
			return 0, err
		}
	}

	return m.lastID, nil
}

// resetID 重置 ID（可选功能）
func (m *idManager) resetID(startID int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	m.lastID = startID
	m.initialized = true
	return m.saveIDUnsafe()
}

// nextIdFunc 获取下一个自增 ID
// 用法：{{nextId}} 或 {{nextId}} - 每次调用都会自增
func nextIdFunc() int64 {
	id, err := globalIDManager.getNextID()
	if err != nil {
		// 如果出错，返回 0（模板中会显示为 0）
		return 0
	}
	return id
}

// currentIdFunc 获取当前 ID（不自增）
// 用法：{{currentId}} - 获取当前 ID 但不自增
func currentIdFunc() int64 {
	id, err := globalIDManager.getCurrentID()
	if err != nil {
		return 0
	}
	return id
}
