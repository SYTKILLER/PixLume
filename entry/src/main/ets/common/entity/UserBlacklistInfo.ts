import { Column } from "../utils/database/decorator/Decorators";

/**
 * 作者黑名单记录
 */
export default class UserBlacklistInfo {
  /**
   * 记录ID，新增时设置为 null 可实现自增
   */
  @Column({
    name: 'id',
    type: 'INTEGER',
    isPrimaryKey: true,
    autoIncrement: true
  })
  id: number | null = null;

  /**
   * 作者用户 ID
   */
  @Column({
    name: 'user_id',
    type: 'INTEGER',
    notNull: true
  })
  userId: number = 0;

  /**
   * 作者昵称（拉黑时快照，用于管理页展示）
   */
  @Column({
    name: 'name',
    type: 'TEXT',
    notNull: true
  })
  name: string = '';

  /**
   * 头像 URL（拉黑时快照）
   */
  @Column({
    name: 'avatar_url',
    type: 'TEXT',
    defaultValue: ''
  })
  avatarUrl: string = '';

  /**
   * 拉黑时间
   */
  @Column({
    name: 'create_time',
    type: 'INTEGER',
    notNull: true
  })
  createTime: number = 0;

  constructor(userId: number = 0, name: string = '', avatarUrl: string = '') {
    this.userId = userId;
    this.name = name;
    this.avatarUrl = avatarUrl;
    this.createTime = new Date().getTime();
  }
}
