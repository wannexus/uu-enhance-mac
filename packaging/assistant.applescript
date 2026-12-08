-- UU远程 增强助手：给不熟终端的人用的图形界面
-- 所有动作都交给 Contents/Resources/scripts/assistant-run.sh，弹窗只负责选择与展示结果

on run
	set resDir to POSIX path of (path to me) & "Contents/Resources/"
	set runner to "/bin/bash " & quoted form of (resDir & "scripts/assistant-run.sh")
	set menuItems to {"一键安装并启动", "重启增强版（清缓存）", "查看当前状态", "加强：不依赖 Clash（需要密码）", "完全卸载"}
	
	repeat
		set picked to choose from list menuItems with title "UU远程 增强助手" with prompt "想做什么？" default items {"一键安装并启动"} OK button name "执行" cancel button name "退出"
		if picked is false then exit repeat
		set op to item 1 of picked
		
		if op is "一键安装并启动" then
			display dialog "先做三件事：把增强副本装到「应用程序」、装好本地证书、后台常驻服务。
装完会弹出一次钥匙串授权，点「允许」即可。" buttons {"取消", "开始"} default button "开始" with title "UU远程 增强助手"
			try
				set r to do shell script runner & " install"
				display dialog r buttons {"好"} default button 1 with title "装好了"
			on error errMsg
				display dialog "出错了：" & errMsg buttons {"好"} default button 1 with title "失败"
			end try
			
		else if op is "重启增强版（清缓存）" then
			try
				set r to do shell script runner & " restart"
				display dialog r buttons {"好"} default button 1 with title "已重启"
			on error errMsg
				display dialog "出错了：" & errMsg buttons {"好"} default button 1 with title "失败"
			end try
			
		else if op is "查看当前状态" then
			try
				set r to do shell script runner & " status"
				display dialog r buttons {"好"} default button 1 with title "当前状态"
			on error errMsg
				display dialog "出错了：" & errMsg buttons {"好"} default button 1 with title "失败"
			end try
			
		else if op is "加强：不依赖 Clash（需要密码）" then
			display dialog "这一步会把 api.nrd.nie.163.com 指到本机、在 443 端口常驻服务、把证书装进系统钥匙串。
好处：以后不开 Clash、不开终端也一直生效。需要输入一次管理员密码。" buttons {"取消", "继续"} default button "继续" with title "加强持久化"
			try
				set r to do shell script runner & " rootinstall" with administrator privileges
				display dialog r buttons {"好"} default button 1 with title "已加强"
			on error errMsg
				display dialog "出错了：" & errMsg buttons {"好"} default button 1 with title "失败"
			end try
			
		else if op is "完全卸载" then
			display dialog "会删掉：增强副本、后台服务、登录自启、权益缓存、本地证书。
原版 UU远程 不动。" buttons {"取消", "卸载"} default button "取消" with title "确认卸载"
			try
				set r to do shell script runner & " uninstall"
				display dialog r buttons {"好"} default button 1 with title "已卸载"
			on error errMsg
				display dialog "出错了：" & errMsg buttons {"好"} default button 1 with title "失败"
			end try
		end if
	end repeat
end run
