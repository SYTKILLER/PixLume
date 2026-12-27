
import AutoTable from '../AutoTable';
import { ValueType } from '../AbsTable';
import { Table } from '../decorator/Decorators';
import { Context } from '@kit.AbilityKit';
import { createLogger } from '../../Logger';
import UserBlacklistInfo from '../../../entity/UserBlacklistInfo';

const logger = createLogger('UserBlacklistTable');

/**
 * 作者黑名单表
 */
@Table({ db: 'pixiv_manager', name: 'user_blacklist' })
export class UserBlacklistTable extends AutoTable<UserBlacklistInfo> {

  constructor(context: Context) {
    super(context, 'pixiv_manager', 'user_blacklist');
  }

  // 返回实体类
  protected getEntityClass(): new (...args: any[]) => UserBlacklistInfo {
    return UserBlacklistInfo;
  }

  /**
   * 获取主键列名
   */
  getColumnId(): string {
    return 'id'
  }

  /**
   * 获取实体ID值
   */
  getEntityId(item: UserBlacklistInfo): ValueType {
    return item.id
  }

  /**
   * 查询全部记录，按拉黑时间倒序
   */
  async queryAll(): Promise<UserBlacklistInfo[]> {
    return this.query(this.getPredicates().orderByDesc('create_time'))
  }

  /**
   * 保存或更新（按 user_id 判断是否存在）
   */
  async saveOrUpdate(item: UserBlacklistInfo): Promise<number> {
    logger.debug('saveOrUpdate', `userId = ${item.userId}`)
    const results = await this.query(
      this.getPredicates().equalTo('user_id', item.userId)
    )
    if (results && results.length > 0) {
      const existing = results[0]
      item.id = existing.id
      return await this.update(item)
    }
    item.id = null
    return await this.insert(item)
  }

  /**
   * 删除指定作者的拉黑记录（按 user_id）
   */
  async deleteByUserId(userId: number): Promise<number> {
    return this.deleteItem(
      this.getPredicates().equalTo('user_id', userId)
    )
  }
}
