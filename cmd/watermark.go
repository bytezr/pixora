package cmd

import (
	"github.com/spf13/cobra"
	"github.com/xiaoheiwowo/xpix/internal/processor"
)

var (
	watermarkText     string
	watermarkImage    string
	watermarkPosition string
	watermarkOpacity  float64
)

var watermarkCmd = &cobra.Command{
	Use:   "watermark [image]",
	Short: "添加文字或图片水印",
	Long: `为图像添加水印，支持：
  - 文字水印 (--text)
  - 图片水印 (--image)
  - 位置控制 (--position: top-left, top-right, top-center, bottom-left, bottom-right, bottom-center, center)
  - 透明度控制 (--opacity)
  - 模板变量：文字水印支持 Go template 语法，可使用 EXIF 元数据变量

模板变量示例：
  {{.Make}} - 相机品牌
  {{.Model}} - 相机型号
  {{.LensModel}} - 镜头型号
  {{.DateTime}} - 拍摄时间（默认格式：2006-01-02 15:04:05）
  {{formatDateTime .DateTimeRaw "2006-01-02"}} - 自定义日期格式
  {{formatDateTime .DateTimeRaw "15:04:05"}} - 自定义时间格式
  {{.ISO}} - ISO 感光度
  {{.FNumber}} - 光圈值
  {{.ExposureTime}} - 快门速度
  {{.FocalLength}} - 焦距
  {{.ExposureBias}} - 曝光补偿
  {{.Width}} x {{.Height}} - 图像尺寸
  {{.Latitude}}, {{.Longitude}} - GPS 坐标
  {{.FileName}} - 文件名

日期格式说明：
  使用 Go 时间格式：2006-01-02 15:04:05
  常用格式示例：
    "2006-01-02" - 日期：2024-01-15
    "15:04:05" - 时间：14:30:25
    "2006/01/02" - 日期：2024/01/15
    "01-02" - 月日：01-15
    "2006年01月02日" - 中文日期：2024年01月15日

常用函数：
  {{now}} - 当前时间
  {{formatDateTime (now) "2006-01-02"}} - 格式化当前时间
  {{nextId}} - 获取下一个自增 ID（每次调用自增，持久化存储）
  {{currentId}} - 获取当前 ID（不自增）
  {{random 100}} - 生成 0-100 之间的随机数
  {{randomInt 1 100}} - 生成 1-100 之间的随机数
  {{upper "text"}} - 转换为大写
  {{lower "TEXT"}} - 转换为小写
  {{trim " text "}} - 去除首尾空格
  {{replace "hello" "l" "L"}} - 替换字符串
  {{contains "hello" "ll"}} - 检查是否包含子串

ID 说明：
  ID 存储在 ~/.config/xpix/id.json 文件中，每次调用 {{nextId}} 会自动递增并保存。
  首次使用时从 0 开始，之后每次调用都会自增 1。

示例：
  xpix watermark image.jpg --text "{{.Make}} {{.Model}} | ISO {{.ISO}} f/{{.FNumber}} {{.ExposureTime}}s"
  xpix watermark image.jpg --text "{{formatDateTime .DateTimeRaw "2006-01-02"}} | {{.Make}} {{.Model}}"
  xpix watermark image.jpg --text "{{formatDateTime (now) "2006-01-02 15:04:05"}} | ID: {{nextId}}"
  xpix watermark image.jpg --text "Photo #{{nextId}} | {{.Make}} {{.Model}}"`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		inputPath := args[0]

		opts := processor.WatermarkOptions{
			Text:     watermarkText,
			Image:    watermarkImage,
			Position: watermarkPosition,
			Opacity:  watermarkOpacity,
		}

		if output == "" {
			output = addSuffix(inputPath, "_watermarked")
		}

		return processor.Watermark(inputPath, output, opts)
	},
}

func init() {
	rootCmd.AddCommand(watermarkCmd)

	watermarkCmd.Flags().StringVarP(&watermarkText, "text", "t", "", "文字水印内容（支持 Go template 语法，可使用 EXIF 变量）")
	watermarkCmd.Flags().StringVar(&watermarkImage, "image", "", "图片水印路径")
	watermarkCmd.Flags().StringVarP(&watermarkPosition, "position", "p", "bottom-center", "水印位置")
	watermarkCmd.Flags().Float64Var(&watermarkOpacity, "opacity", 0.5, "水印透明度 (0-1)")
	watermarkCmd.Flags().StringVarP(&output, "output", "o", "", "输出文件路径")
}

