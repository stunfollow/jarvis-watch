// 手表服务卡片：显示 JARVIS 状态和最近一条，点一下打开 App。
import { formBindingData, FormExtensionAbility } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';

export default class JarvisFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    return formBindingData.createFormBindingData({
      agent: 'host-b.Jarvis',
      status: '待机',
      reply: 'JARVIS 就绪'
    });
  }

  onFormEvent(formId: string, message: string): void {
    // M0 卡片暂不处理按钮事件，点击整卡直接 router 打开 App
  }

  onRemoveForm(formId: string): void {
  }
}
