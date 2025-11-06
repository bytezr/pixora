package cmd

import (
	"fmt"

	"github.com/spf13/cobra"
	"github.com/xiaoheiwowo/xpix/internal/processor"
)

var lutCmd = &cobra.Command{
	Use:   "lut",
	Short: "列出可用的 LUT 滤镜",
	Long:  `列出所有可用的预设 LUT 滤镜模板`,
	Run: func(cmd *cobra.Command, args []string) {
		fmt.Println("可用的 LUT 滤镜模板：")
		fmt.Println()

		for name, lut := range processor.PresetLUTs {
			fmt.Printf("  %-10s - %s (%s)\n", name, lut.Name, lut.Description)
		}

		fmt.Println()
		fmt.Println("使用方法：")
		fmt.Println("  xpix adjust photo.jpg --lut FL")
	},
}

func init() {
	rootCmd.AddCommand(lutCmd)
}

